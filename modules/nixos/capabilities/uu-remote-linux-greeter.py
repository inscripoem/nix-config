"""Prepare and revoke access to a different user's greeter Wayland socket."""

import argparse
import json
import os
from pathlib import Path
import pwd
import re
import selectors
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import time


class AccessError(Exception):
    pass


def command(argv, *, account=None, env=None, pass_fds=(), stdin=None):
    credentials = {}
    if account is not None and os.geteuid() != account.pw_uid:
        credentials = {
            "user": account.pw_uid,
            "group": account.pw_gid,
            "extra_groups": os.getgrouplist(account.pw_name, account.pw_gid),
        }
    process = subprocess.Popen(
        argv, stdin=subprocess.PIPE if stdin is not None else subprocess.DEVNULL,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        env=env, pass_fds=pass_fds, **credentials,
    )
    output = {"stdout": bytearray(), "stderr": bytearray()}
    pending = memoryview(stdin.encode() if stdin is not None else b"")
    deadline = time.monotonic() + 10
    try:
        with selectors.DefaultSelector() as selector:
            for name in output:
                stream = getattr(process, name)
                os.set_blocking(stream.fileno(), False)
                selector.register(stream, selectors.EVENT_READ, name)
            if process.stdin is not None:
                os.set_blocking(process.stdin.fileno(), False)
                selector.register(process.stdin, selectors.EVENT_WRITE, "stdin")
            while selector.get_map():
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise subprocess.TimeoutExpired(argv, 10)
                for item, _ in selector.select(remaining):
                    if item.data == "stdin":
                        try:
                            pending = pending[os.write(item.fd, pending[:65536]):]
                        except BrokenPipeError:
                            pending = pending[:0]
                        except BlockingIOError:
                            continue
                        if not pending:
                            selector.unregister(item.fileobj)
                            item.fileobj.close()
                        continue
                    try:
                        block = os.read(item.fd, 65536)
                    except BlockingIOError:
                        continue
                    if not block:
                        selector.unregister(item.fileobj)
                        item.fileobj.close()
                        continue
                    output[item.data].extend(block)
                    if sum(map(len, output.values())) > 1024 * 1024:
                        raise AccessError("Greeter command output exceeded the limit")
            status = process.wait(timeout=max(0.01, deadline - time.monotonic()))
        return subprocess.CompletedProcess(
            argv, status, output["stdout"].decode(errors="replace"),
            output["stderr"].decode(errors="replace"),
        )
    finally:
        if process.poll() is None:
            process.kill()
        process.wait()
        for stream in (process.stdin, process.stdout, process.stderr):
            if stream is not None:
                stream.close()


def user_environment(account):
    return {
        **os.environ,
        "XDG_RUNTIME_DIR": f"/run/user/{account.pw_uid}",
        "DBUS_SESSION_BUS_ADDRESS": f"unix:path=/run/user/{account.pw_uid}/bus",
    }


def greeter_needed(systemctl, account):
    state = command([systemctl, "is-system-running"]).stdout.strip()
    if state == "stopping":
        return False
    env = user_environment(account)
    result = command(
        [systemctl, "--user", "show", "graphical-session.target", "-p", "ActiveState", "--value"],
        account=account, env=env,
    )
    if result.returncode != 0 or result.stdout.strip() != "active":
        return True
    # PartOf stops the host before the target itself becomes inactive. A queued
    # stop must allow the asynchronous greeter start during that interval.
    jobs = command(
        [systemctl, "--user", "list-jobs", "--no-legend", "--no-pager", "--plain"],
        account=account, env=env,
    )
    return any(
        len(fields := line.split()) >= 3
        and fields[1] == "graphical-session.target"
        and fields[2] in {"stop", "restart"}
        for line in jobs.stdout.splitlines()
    )


def open_owned(path, owner, kind):
    fd = os.open(path, os.O_PATH | os.O_NOFOLLOW | os.O_CLOEXEC)
    info = os.fstat(fd)
    if info.st_uid != owner or stat.S_IFMT(info.st_mode) != kind:
        os.close(fd)
        raise AccessError("Unexpected greeter path type or owner")
    return fd


def read_acl(getfacl, fd):
    result = command(
        [getfacl, "--access", "--omit-header", "--no-effective", "--numeric", f"/proc/self/fd/{fd}"],
        pass_fds=(fd,),
    )
    if result.returncode != 0:
        raise AccessError("Cannot read greeter permissions")
    return dict(line.rsplit(":", 1) for line in result.stdout.splitlines() if line)


def write_acl(setfacl, fd, acl):
    text = "".join(f"{name}:{mode}\n" for name, mode in acl.items())
    result = command(
        [setfacl, "--no-mask", "--set-file=-", f"/proc/self/fd/{fd}"],
        pass_fds=(fd,), stdin=text,
    )
    if result.returncode != 0:
        raise AccessError("Cannot update greeter permissions")


def permission_bits(mode):
    return sum(bit for char, bit in zip(mode, (4, 2, 1)) if char != "-")


def permission_text(bits):
    return "".join(char if bits & bit else "-" for char, bit in zip("rwx", (4, 2, 1)))


def granted_acl(original, uid, mode):
    result = dict(original)
    old_mask = permission_bits(original.get("mask:", original["group:"]))
    # Widening a mask must not silently enable another user's masked rights.
    for name, value in original.items():
        if name.startswith("group:") or (name.startswith("user:") and name != "user:"):
            result[name] = permission_text(permission_bits(value) & old_mask)
    name = f"user:{uid}"
    desired = permission_bits(result.get(name, "---")) | permission_bits(mode)
    result[name] = permission_text(desired)
    result["mask:"] = permission_text(old_mask | desired)
    return result


def private_state_dir(directory):
    directory.mkdir(mode=0o700, exist_ok=True)
    fd = open_owned(directory, 0, stat.S_IFDIR)
    try:
        if os.fstat(fd).st_mode & 0o077:
            raise AccessError("Greeter state directory must be root-private")
    finally:
        os.close(fd)


def atomic_write(path, text):
    fd, temporary = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    try:
        with os.fdopen(fd, "w") as output:
            output.write(text)
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def grant(args, path, kind, mode, records, greeter_uid, user_uid):
    fd = open_owned(path, greeter_uid, kind)
    try:
        info = os.fstat(fd)
        original = read_acl(args.getfacl, fd)
        updated = granted_acl(original, user_uid, mode)
        records.append({
            "path": str(path), "owner": greeter_uid, "kind": kind,
            "device": info.st_dev, "inode": info.st_ino,
            "original": original, "granted": updated,
        })
        # Write ahead: ExecStopPost can undo a grant even if preparation is killed.
        atomic_write(args.state_dir / "grants.json", json.dumps(records))
        write_acl(args.setfacl, fd, updated)
    finally:
        os.close(fd)


def cleanup(args):
    private_state_dir(args.state_dir)
    ledger = args.state_dir / "grants.json"
    if ledger.exists():
        with ledger.open() as source:
            records = json.load(source)
        for record in reversed(records):
            try:
                fd = open_owned(record["path"], record["owner"], record["kind"])
            except (FileNotFoundError, AccessError):
                continue
            try:
                info = os.fstat(fd)
                if (info.st_dev, info.st_ino) != (record["device"], record["inode"]):
                    continue
                current = read_acl(args.getfacl, fd)
                if current in (record["original"], record["granted"]):
                    restored = record["original"]
                else:
                    # Preserve unrelated ACL edits made while the service was active.
                    restored = dict(current)
                    name = f"user:{pwd.getpwnam(args.user).pw_uid}"
                    if name in record["original"]:
                        restored[name] = record["original"][name]
                    else:
                        restored.pop(name, None)
                    # The widened mask belongs to our temporary grant, even
                    # when another ACL entry was edited during the session.
                    restored["mask:"] = record["original"].get("mask:", record["original"]["group:"])
                write_acl(args.setfacl, fd, restored)
            finally:
                os.close(fd)
        ledger.unlink()
    (args.state_dir / "session.env").unlink(missing_ok=True)


def environment_file(values):
    lines = []
    for name, value in values.items():
        if any(ord(char) < 32 for char in value):
            raise AccessError("Invalid greeter session metadata")
        quoted = value.replace("\\", "\\\\").replace('"', '\\"').replace("$", "\\$").replace("`", "\\`")
        lines.append(f'{name}="{quoted}"\n')
    return "".join(lines)


def prepare(args):
    account = pwd.getpwnam(args.user)
    greeter = pwd.getpwnam(args.greeter_user)
    if account.pw_uid == 0 or greeter.pw_uid == 0 or greeter.pw_uid == account.pw_uid:
        raise AccessError("Greeter and host must be distinct non-root users")
    cleanup(args)
    print("event=greeter-prepare", flush=True)
    directory = Path(f"/run/user/{greeter.pw_uid}")
    deadline = time.monotonic() + args.timeout
    while time.monotonic() < deadline:
        if not greeter_needed(args.systemctl, account):
            return
        if not Path(f"/run/user/{account.pw_uid}/bus").is_socket() or not directory.exists():
            time.sleep(0.5)
            continue
        runtime_fd = open_owned(directory, greeter.pw_uid, stat.S_IFDIR)
        os.close(runtime_fd)
        candidates = sorted(path for path in directory.iterdir() if re.fullmatch(r"wayland-\d+", path.name))
        for path in candidates:
            fd = open_owned(path, greeter.pw_uid, stat.S_IFSOCK)
            os.close(fd)
            connection = socket.socket(socket.AF_UNIX)
            connection.settimeout(1)
            try:
                connection.connect(str(path))
                peer = struct.unpack("3i", connection.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
                if peer[1] != greeter.pw_uid:
                    raise AccessError("Unexpected greeter socket peer")
            except (ConnectionRefusedError, FileNotFoundError, TimeoutError):
                continue
            finally:
                connection.close()
            values = {
                **{name: value for name, value in user_environment(account).items()
                   if name in {"XDG_RUNTIME_DIR", "DBUS_SESSION_BUS_ADDRESS"}},
                "WAYLAND_DISPLAY": str(path), "XDG_SESSION_TYPE": "wayland",
                "XDG_CURRENT_DESKTOP": "niri", "UU_WAYLAND_MULTISCREEN": "0",
            }
            ipc = sorted(directory.glob("niri.*.sock"))
            if ipc:
                ipc_fd = open_owned(ipc[0], greeter.pw_uid, stat.S_IFSOCK)
                os.close(ipc_fd)
                result = command(
                    [args.niri, "msg", "--json", "outputs"],
                    account=greeter,
                    env={**user_environment(greeter), "NIRI_SOCKET": str(ipc[0])},
                )
                if result.returncode != 0:
                    continue
                outputs = json.loads(result.stdout)
                if not isinstance(outputs, dict) or any(not isinstance(output, dict) for output in outputs.values()):
                    raise AccessError("Invalid greeter output metadata")
                enabled = sorted(name for name, output in outputs.items() if output.get("logical") is not None)
                if not enabled:
                    continue
                values["NIRI_SOCKET"] = str(ipc[0])
                values["UU_WAYLAND_OUTPUT"] = enabled[0]
            records = []
            grant(args, directory, stat.S_IFDIR, "--x", records, greeter.pw_uid, account.pw_uid)
            grant(args, path, stat.S_IFSOCK, "rw-", records, greeter.pw_uid, account.pw_uid)
            env = {**os.environ, **values, "UU_CONFIG": f"/run/user/{account.pw_uid}/uuremote-greeter-probe/config.json"}
            while time.monotonic() < deadline:
                if not greeter_needed(args.systemctl, account):
                    cleanup(args)
                    return
                probe = command([args.probe, "desktop-probe"], account=account, env=env)
                if probe.returncode == 0:
                    atomic_write(args.state_dir / "session.env", environment_file(values))
                    print("event=greeter-ready capture=wayland host=unprivileged", flush=True)
                    return
                time.sleep(0.5)
            break
        time.sleep(0.5)
    raise AccessError("Timed out waiting for a usable greeter Wayland capture")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("condition", "prepare", "cleanup"))
    parser.add_argument("--user", required=True)
    parser.add_argument("--greeter-user", required=True)
    parser.add_argument("--state-dir", type=Path, default=Path("/run/uuremote-greeter"))
    parser.add_argument("--systemctl", default="systemctl")
    parser.add_argument("--getfacl", default="getfacl")
    parser.add_argument("--setfacl", default="setfacl")
    parser.add_argument("--niri", default="niri")
    parser.add_argument("--probe", default="uuremote-server")
    parser.add_argument("--timeout", type=int, default=180)
    args = parser.parse_args()
    if args.action == "condition":
        return 0 if greeter_needed(args.systemctl, pwd.getpwnam(args.user)) else 1
    if os.geteuid() != 0:
        raise AccessError("Permission preparation and cleanup require root")
    if args.action == "prepare":
        prepare(args)
    else:
        cleanup(args)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (AccessError, OSError, ValueError, subprocess.TimeoutExpired) as error:
        print(f"uuremote-greeter: {error if isinstance(error, AccessError) else type(error).__name__}", file=sys.stderr)
        sys.exit(1)
