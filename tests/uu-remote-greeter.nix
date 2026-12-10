{ inputs }:
{ pkgs, ... }:

let
  greeterConfig = pkgs.writeText "uu-test-greeter.conf" ''
    xwayland disable
    output * mode 1280x720
    output * bg "#203040" solid_color
  '';
  desktopConfig = pkgs.writeText "uu-test-desktop.conf" ''
    xwayland disable
    output * mode 1024x768
    output * bg "#405060" solid_color
    exec sh -c 'systemctl --user import-environment WAYLAND_DISPLAY XDG_CURRENT_DESKTOP XDG_SESSION_TYPE && systemctl --user start test-desktop.target'
  '';
in
{
  name = "uu-remote-greeter";
  node.pkgsReadOnly = false;
  node.specialArgs = {
    inherit inputs;
    vars.username = "alice";
  };

  nodes.machine = { pkgs, ... }: {
    imports = [ ../modules/nixos/capabilities/uu-remote-linux.nix ];
    documentation.enable = false;
    users.users = {
      alice = {
        isNormalUser = true;
        uid = 1000;
      };
      greeter = {
        isNormalUser = true;
        uid = 1001;
        linger = true;
      };
      observer = {
        isNormalUser = true;
        uid = 1002;
      };
    };
    modules.capabilities.uu-remote-linux = {
      enable = true;
      greeter = {
        enable = true;
        user = "greeter";
        timeout = 45;
      };
    };
    systemd.services.display-manager = {
      description = "Isolated Wayland greeter fixture";
      requires = [ "user@1001.service" ];
      after = [ "user@1001.service" ];
      wantedBy = [ "multi-user.target" ];
      environment = {
        XDG_RUNTIME_DIR = "/run/user/1001";
        DBUS_SESSION_BUS_ADDRESS = "unix:path=/run/user/1001/bus";
        XDG_CURRENT_DESKTOP = "sway";
        XDG_SESSION_TYPE = "wayland";
        WLR_BACKENDS = "headless";
        WLR_RENDERER = "pixman";
        WLR_LIBINPUT_NO_DEVICES = "1";
      };
      serviceConfig = {
        User = "greeter";
        ExecStart = "${pkgs.sway-unwrapped}/bin/sway -c ${greeterConfig}";
      };
    };
    systemd.user.targets.test-desktop.unitConfig = {
      Wants = [ "graphical-session.target" ];
      Before = [ "graphical-session.target" ];
    };
    environment.systemPackages = [
      pkgs.sway-unwrapped
      pkgs.python3
      pkgs.acl
      pkgs.util-linux
    ];
  };

  testScript = ''
    import shlex

    def alice(cmd):
        return "runuser -u alice -- env XDG_RUNTIME_DIR=/run/user/1000 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus sh -c " + shlex.quote(cmd)

    def main_pid(unit, user=False):
        cmd = "systemctl " + ("--user " if user else "") + "show " + unit + " -p MainPID --value"
        return int(machine.succeed(alice(cmd) if user else cmd).strip())

    def assert_unprivileged(pid):
        uid = machine.succeed(f"awk '/^Uid:/ {{print $2}}' /proc/{pid}/status").strip()
        assert uid == "1000", f"host ran with unexpected UID {uid}"

    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("user@1000.service")
    machine.wait_for_unit("user@1001.service")

    with subtest("root helper grants only the intended access and restores ACLs"):
        machine.succeed("PYTHONDONTWRITEBYTECODE=1 python3 ${./test_uu_remote_greeter.py} ${../modules/nixos/capabilities/uu-remote-linux-greeter.py}")

    with subtest("greeter host runs as the desktop user before graphical login"):
        machine.wait_for_unit("uuremote-greeter.service")
        assert_unprivileged(main_pid("uuremote-greeter.service"))
        machine.fail(alice("systemctl --user is-active --quiet uuremote-native.service"))
        machine.wait_until_fails(alice("flock -n /run/user/1000/uuremote-native.lock true"))
        values = dict(shlex.split(line)[0].split("=", 1) for line in machine.succeed("cat /run/uuremote-greeter/session.env").splitlines())
        display = values["WAYLAND_DISPLAY"]
        probe = machine.succeed(alice(f"env UU_CONFIG=/tmp/uu-probe/config.json UU_DESKTOP_BACKEND=wayland WAYLAND_DISPLAY={display} uuremote-server desktop-probe"))
        assert "width=1280 height=720" in probe, probe
        machine.fail(alice("test -r /run/uuremote-greeter/session.env"))
        machine.fail(alice("ls /run/user/1001"))

    with subtest("graphical login stops the greeter, revokes access and starts the desktop host"):
        machine.succeed(alice("systemd-run --user --unit=test-sway --setenv=WLR_BACKENDS=headless --setenv=WLR_RENDERER=pixman --setenv=WLR_LIBINPUT_NO_DEVICES=1 --setenv=XDG_CURRENT_DESKTOP=sway --setenv=XDG_SESSION_TYPE=wayland sway -c ${desktopConfig}"))
        machine.wait_until_succeeds(alice("systemctl --user is-active --quiet uuremote-native.service"))
        assert_unprivileged(main_pid("uuremote-native.service", user=True))
        machine.wait_until_fails("systemctl is-active --quiet uuremote-greeter.service")
        machine.fail(alice("test -x /run/user/1001"))
        machine.wait_until_fails(alice("flock -n /run/user/1000/uuremote-native.lock true"))
        probe = machine.succeed(alice("systemd-run --user --pipe --wait --collect --setenv=UU_CONFIG=/tmp/uu-probe/config.json --setenv=UU_DESKTOP_BACKEND=wayland /run/current-system/sw/bin/uuremote-server desktop-probe"))
        assert "width=1024 height=768" in probe, probe
        machine.succeed(alice("systemctl --user restart uuremote-native.service"))
        machine.wait_until_succeeds(alice("systemctl --user is-active --quiet uuremote-native.service"))
        machine.fail("systemctl is-active --quiet uuremote-greeter.service")

    with subtest("logout resumes the same user's greeter host without blocking the target stop"):
        machine.succeed(alice("timeout 30 systemctl --user stop graphical-session.target"))
        machine.wait_for_unit("uuremote-greeter.service")
        assert_unprivileged(main_pid("uuremote-greeter.service"))
        machine.fail(alice("systemctl --user is-active --quiet uuremote-native.service"))
        machine.wait_until_fails(alice("flock -n /run/user/1000/uuremote-native.lock true"))

    with subtest("repeated login and logout do not trip the provider start limit"):
        for _ in range(4):
            machine.succeed(alice("systemctl --user restart test-desktop.target"))
            machine.wait_until_succeeds(alice("systemctl --user is-active --quiet uuremote-native.service"))
            machine.fail("systemctl is-active --quiet uuremote-greeter.service")
            machine.succeed(alice("timeout 30 systemctl --user stop graphical-session.target"))
            machine.wait_for_unit("uuremote-greeter.service")

    with subtest("restarting the display manager refreshes capture and socket permissions"):
        machine.succeed("systemctl restart display-manager.service")
        machine.wait_for_unit("uuremote-greeter.service")
        assert_unprivileged(main_pid("uuremote-greeter.service"))
        machine.succeed("systemctl stop uuremote-greeter.service")
        machine.fail(alice("test -x /run/user/1001"))
        machine.succeed(alice("flock -n /run/user/1000/uuremote-native.lock true"))
  '';
}
