"""Exercise real ACL grants using the VM's alice, greeter and observer accounts."""

import importlib.util
import os
from pathlib import Path
import pwd
import socket
import stat
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest


spec = importlib.util.spec_from_file_location("greeter_access", sys.argv.pop(1))
access = importlib.util.module_from_spec(spec)
spec.loader.exec_module(access)


class GreeterAccessTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="uu-greeter-acl-")
        self.base = Path(self.temporary.name)
        self.base.chmod(0o755)
        self.user = pwd.getpwnam("alice")
        self.greeter = pwd.getpwnam("greeter")
        self.observer = pwd.getpwnam("observer")
        self.runtime = self.base / "runtime"
        self.runtime.mkdir(mode=0o700)
        os.chown(self.runtime, self.greeter.pw_uid, self.greeter.pw_gid)
        self.args = SimpleNamespace(
            user="alice", state_dir=self.base / "state", getfacl="getfacl", setfacl="setfacl",
        )
        access.private_state_dir(self.args.state_dir)
        self.listeners = []
        self.endpoint = self.listen("wayland-0")
        self.private = self.listen("unrelated-private-socket")
        self.original_runtime = self.acl(self.runtime, stat.S_IFDIR)
        self.original_socket = self.acl(self.endpoint, stat.S_IFSOCK)

    def tearDown(self):
        access.cleanup(self.args)
        for listener in self.listeners:
            listener.close()
        self.temporary.cleanup()

    def listen(self, name):
        path = self.runtime / name
        listener = socket.socket(socket.AF_UNIX)
        listener.bind(str(path))
        listener.listen(8)
        os.chown(path, self.greeter.pw_uid, self.greeter.pw_gid)
        path.chmod(0o600)
        self.listeners.append(listener)
        return path

    def acl(self, path, kind):
        fd = access.open_owned(path, self.greeter.pw_uid, kind)
        try:
            return access.read_acl(self.args.getfacl, fd)
        finally:
            os.close(fd)

    def can_connect(self, path, account):
        result = subprocess.run(
            [sys.executable, "-c", "import socket,sys; s=socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); s.close()", str(path)],
            user=account.pw_uid, group=account.pw_gid, extra_groups=[],
            cwd="/", capture_output=True,
        )
        return result.returncode == 0

    def grant(self):
        records = []
        access.grant(self.args, self.runtime, stat.S_IFDIR, "--x", records, self.greeter.pw_uid, self.user.pw_uid)
        access.grant(self.args, self.endpoint, stat.S_IFSOCK, "rw-", records, self.greeter.pw_uid, self.user.pw_uid)

    def test_only_host_user_and_selected_socket_gain_access(self):
        self.assertFalse(self.can_connect(self.endpoint, self.user))
        self.grant()
        self.assertTrue(self.can_connect(self.endpoint, self.user))
        self.assertFalse(self.can_connect(self.endpoint, self.observer))
        self.assertFalse(self.can_connect(self.private, self.user))
        result = subprocess.run(
            [sys.executable, "-c", "import os,sys; os.listdir(sys.argv[1])", str(self.runtime)],
            user=self.user.pw_uid, group=self.user.pw_gid, extra_groups=[],
            cwd="/", capture_output=True,
        )
        self.assertNotEqual(result.returncode, 0)
        access.cleanup(self.args)
        self.assertEqual(self.acl(self.runtime, stat.S_IFDIR), self.original_runtime)
        self.assertEqual(self.acl(self.endpoint, stat.S_IFSOCK), self.original_socket)
        self.assertFalse(self.can_connect(self.endpoint, self.user))

    def test_mask_expansion_does_not_enable_observer_permissions(self):
        fd = access.open_owned(self.runtime, self.greeter.pw_uid, stat.S_IFDIR)
        try:
            original = dict(self.original_runtime)
            original[f"user:{self.observer.pw_uid}"] = "rwx"
            original["mask:"] = "---"
            access.write_acl(self.args.setfacl, fd, original)
        finally:
            os.close(fd)
        self.grant()
        self.assertTrue(self.can_connect(self.endpoint, self.user))
        self.assertFalse(self.can_connect(self.endpoint, self.observer))
        access.cleanup(self.args)
        self.assertEqual(self.acl(self.runtime, stat.S_IFDIR), original)

    def test_symlink_and_wrong_owner_are_rejected(self):
        link = self.runtime / "wayland-2"
        link.symlink_to(self.endpoint)
        with self.assertRaises(access.AccessError):
            access.open_owned(link, self.greeter.pw_uid, stat.S_IFSOCK)
        with self.assertRaises(access.AccessError):
            access.open_owned(self.endpoint, 0, stat.S_IFSOCK)
        self.assertEqual(self.acl(self.endpoint, stat.S_IFSOCK), self.original_socket)

    def test_cleanup_does_not_modify_replaced_socket(self):
        self.grant()
        self.endpoint.unlink()
        replacement = self.listen("wayland-0")
        expected = self.acl(replacement, stat.S_IFSOCK)
        access.cleanup(self.args)
        self.assertEqual(self.acl(replacement, stat.S_IFSOCK), expected)
        self.assertEqual(self.acl(self.runtime, stat.S_IFDIR), self.original_runtime)

    def test_cleanup_preserves_unrelated_acl_changes(self):
        runtime_fd = access.open_owned(self.runtime, self.greeter.pw_uid, stat.S_IFDIR)
        try:
            allowed = dict(self.original_runtime)
            allowed[f"user:{self.observer.pw_uid}"] = "--x"
            allowed["mask:"] = "--x"
            access.write_acl(self.args.setfacl, runtime_fd, allowed)
        finally:
            os.close(runtime_fd)
        self.grant()
        fd = access.open_owned(self.endpoint, self.greeter.pw_uid, stat.S_IFSOCK)
        try:
            changed = access.read_acl(self.args.getfacl, fd)
            changed[f"user:{self.observer.pw_uid}"] = "rw-"
            access.write_acl(self.args.setfacl, fd, changed)
        finally:
            os.close(fd)
        self.assertTrue(self.can_connect(self.endpoint, self.observer))
        access.cleanup(self.args)
        restored = self.acl(self.endpoint, stat.S_IFSOCK)
        self.assertNotIn(f"user:{self.user.pw_uid}", restored)
        self.assertEqual(restored[f"user:{self.observer.pw_uid}"], "rw-")
        self.assertFalse(self.can_connect(self.endpoint, self.observer))

    def test_cleanup_does_not_enable_previously_masked_host_rights(self):
        fd = access.open_owned(self.runtime, self.greeter.pw_uid, stat.S_IFDIR)
        try:
            original = dict(self.original_runtime)
            original[f"user:{self.user.pw_uid}"] = "rwx"
            original["mask:"] = "---"
            access.write_acl(self.args.setfacl, fd, original)
        finally:
            os.close(fd)
        self.grant()
        fd = access.open_owned(self.runtime, self.greeter.pw_uid, stat.S_IFDIR)
        try:
            changed = access.read_acl(self.args.getfacl, fd)
            changed[f"user:{self.observer.pw_uid}"] = "--x"
            access.write_acl(self.args.setfacl, fd, changed)
        finally:
            os.close(fd)
        access.cleanup(self.args)
        restored = self.acl(self.runtime, stat.S_IFDIR)
        self.assertEqual(restored[f"user:{self.user.pw_uid}"], "rwx")
        self.assertEqual(restored["mask:"], "---")
        self.assertFalse(self.can_connect(self.endpoint, self.user))

    def test_session_metadata_cannot_add_environment_variables(self):
        with self.assertRaises(access.AccessError):
            access.environment_file({"WAYLAND_DISPLAY": "/run/example\nLD_PRELOAD=example"})

    def test_user_owned_state_directory_is_rejected(self):
        foreign = self.base / "foreign-state"
        foreign.mkdir(mode=0o700)
        os.chown(foreign, self.user.pw_uid, self.user.pw_gid)
        with self.assertRaises(access.AccessError):
            access.private_state_dir(foreign)

    def test_command_output_is_bounded(self):
        with self.assertRaises(access.AccessError):
            access.command([sys.executable, "-c", "import os; os.write(1, b'x' * (2 * 1024 * 1024))"])

    def test_greeter_query_child_drops_root_identity(self):
        result = access.command(
            [sys.executable, "-I", "-c", "import os; print(os.getuid(), os.getgid())"],
            account=self.greeter,
        )
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout.strip(), f"{self.greeter.pw_uid} {self.greeter.pw_gid}")


if __name__ == "__main__":
    unittest.main(verbosity=2)
