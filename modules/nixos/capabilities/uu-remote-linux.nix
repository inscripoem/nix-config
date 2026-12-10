# Upstream source and packaging are pinned in flake.nix; updates require a
# review of the new revision and the local TLS patch. See docs/remote-desktop.md.
{
  config,
  lib,
  pkgs,
  inputs,
  vars,
  ...
}:

let
  cfg = config.modules.capabilities.uu-remote-linux;
  user = config.users.users.${vars.username};
  stateDirectory = "/run/uuremote-greeter";
  runtimePackages =
    with pkgs;
    [
      bash
      dbus
      glib
      pipewire
      pulseaudio
      wireplumber
    ]
    ++ lib.optional config.programs.niri.enable config.programs.niri.package;
  package =
    (pkgs.callPackage "${inputs.uu-remote-linux}/packaging/nix/package.nix" {
      withViewer = false;
      withPortal = false;
    }).overrideAttrs
      (old: {
        patches = (old.patches or [ ]) ++ [ ./uu-remote-linux-tls.patch ];
        # Disabling assistance also removes the upstream host window. Offer the
        # explicit sign-in command instead of a launcher that cannot show it.
        postInstall = old.postInstall + ''
          substituteInPlace "$out/share/applications/uu-remote-linux.desktop" \
            --replace-fail 'Exec=uuremote-server show' 'Exec=uuremote-server login' \
            --replace-fail 'Name=UU 远程 Linux 主机' 'Name=UU 远程 Linux 被控端登录' \
            --replace-fail 'Name[en]=UU Remote Linux Host' 'Name[en]=UU Remote Linux Host Sign-in' \
            --replace-fail 'GenericName=Remote assistance host' 'GenericName=Remote host sign-in' \
            --replace-fail '远程协助与扫码登录' '扫码登录' \
            --replace-fail 'remote assistance and QR sign-in' 'QR sign-in'
        '';
      });
  accessHelper = pkgs.writeShellScriptBin "uuremote-greeter-access" ''
    exec ${pkgs.python3}/bin/python3 -I -B ${./uu-remote-linux-greeter.py} \
      ${
        lib.escapeShellArgs [
          "--user"
          vars.username
          "--greeter-user"
          cfg.greeter.user
          "--state-dir"
          stateDirectory
          "--systemctl"
          "${pkgs.systemd}/bin/systemctl"
          "--getfacl"
          "${pkgs.acl}/bin/getfacl"
          "--setfacl"
          "${pkgs.acl}/bin/setfacl"
          "--niri"
          (if config.programs.niri.enable then "${config.programs.niri.package}/bin/niri" else "niri")
          "--probe"
          "${config.services.uu-remote-linux.package}/bin/uuremote-server"
          "--timeout"
          (toString cfg.greeter.timeout)
        ]
      } "$@"
  '';
  lockedHost = pkgs.writeShellScript "uuremote-host" ''
    set -eu
    if [ "''${UU_GREETER_SESSION:-0}" = 1 ]; then
      ${accessHelper}/bin/uuremote-greeter-access condition || exit 0
    fi
    exec ${pkgs.util-linux}/bin/flock --no-fork --nonblock --conflict-exit-code 75 \
      "''${XDG_RUNTIME_DIR:?}/uuremote-native.lock" \
      ${config.services.uu-remote-linux.package}/bin/uuremote-server
  '';
in
{
  imports = [ "${inputs.uu-remote-linux}/packaging/nix/module.nix" ];

  options.modules.capabilities.uu-remote-linux = {
    enable = lib.mkEnableOption "the unofficial UU Remote host for native Wayland sessions";
    greeter = {
      enable = lib.mkEnableOption "UU Remote access to the greeter with automatic desktop handoff";
      user = lib.mkOption {
        type = lib.types.str;
        default = "dms-greeter";
        description = "Account running the Wayland greeter compositor.";
      };
      timeout = lib.mkOption {
        type = lib.types.ints.positive;
        default = 180;
        description = "Seconds to wait for a usable greeter capture before retrying.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    services.uu-remote-linux = {
      enable = true;
      inherit package;
      uinput.enable = true;
      settings = {
        UU_DESKTOP_BACKEND = "wayland";
        UU_LOGIN_WINDOW = "0";
        UU_REMOTE_ASSIST = "0";
        UU_PORT_MAPPING = "0";
        UU_WALLPAPER_UPLOAD = "0";
        UU_WOL_HELPER = "0";
        UU_USE_PROXY = "0";
        UU_REQUIRE_WSS = "1";
        UU_CONFIG = lib.mkIf cfg.greeter.enable (lib.mkDefault "${user.home}/.config/uuremote/config.json");
      };
    };

    systemd.user.services.uuremote-native = {
      unitConfig.ConditionUser = vars.username;
      startLimitIntervalSec = lib.mkIf cfg.greeter.enable 0;
      serviceConfig = {
        UMask = "0077";
        ExecStart = lib.mkIf cfg.greeter.enable (
          lib.mkForce [
            ""
            "${lockedHost}"
          ]
        );
        ExecStartPre = lib.mkIf cfg.greeter.enable [
          "${pkgs.systemd}/bin/systemctl stop uuremote-greeter.service"
        ];
        # Do not wait for the greeter: this stop belongs to the graphical
        # target's own stop job, which has to complete before the greeter starts.
        ExecStopPost = lib.mkIf cfg.greeter.enable [
          "-${pkgs.systemd}/bin/systemctl --no-block start uuremote-greeter.service"
        ];
        KillMode = lib.mkIf cfg.greeter.enable "control-group";
        TimeoutStopSec = lib.mkIf cfg.greeter.enable 20;
      };
      # NixOS gives services a fixed PATH. Supply the audio helpers and niri
      # IPC client explicitly; upstream wraps FFmpeg and wl-clipboard.
      path = runtimePackages;
    };

    assertions = lib.optionals cfg.greeter.enable [
      {
        assertion = !config.services.displayManager.autoLogin.enable;
        message = "UU greeter access requires a greeter session (automatic login must be disabled).";
      }
      {
        assertion = cfg.greeter.user != vars.username && config.users.users ? ${cfg.greeter.user};
        message = "UU greeter access requires a separate, configured greeter account.";
      }
    ];
    users.users.${vars.username} = lib.mkIf cfg.greeter.enable {
      linger = true;
      extraGroups = [ "uinput" ];
    };
    systemd.tmpfiles.rules = lib.optionals cfg.greeter.enable [
      "d ${stateDirectory} 0700 root root -"
    ];
    security.polkit = lib.mkIf cfg.greeter.enable {
      enable = true;
      extraConfig = ''
        polkit.addRule(function(action, subject) {
          if (action.id == "org.freedesktop.systemd1.manage-units" &&
              action.lookup("unit") == "uuremote-greeter.service" &&
              ["start", "stop", "restart"].indexOf(action.lookup("verb")) >= 0 &&
              subject.user == ${builtins.toJSON vars.username}) {
            return polkit.Result.YES;
          }
        });
      '';
    };
    systemd.services = lib.mkIf cfg.greeter.enable {
      uuremote-greeter = {
        description = "UU Remote greeter host";
        requires = [ "display-manager.service" ];
        after = [
          "display-manager.service"
          "systemd-logind.service"
          "systemd-tmpfiles-setup.service"
        ];
        partOf = [ "display-manager.service" ];
        wantedBy = [ "multi-user.target" ];
        path = runtimePackages;
        environment =
          (lib.filterAttrs (_: value: value != null) config.services.uu-remote-linux.settings)
          // {
            UU_INPUT_BACKEND = "uinput";
            UU_AUDIO = "0";
            UU_GREETER_SESSION = "1";
          };
        # Counted starts include normal login/logout handoffs. Throttle real
        # failures with RestartSec rather than blocking a subsequent login.
        startLimitIntervalSec = 0;
        serviceConfig = {
          User = vars.username;
          Group = user.group;
          UMask = "0077";
          EnvironmentFile = "-${stateDirectory}/session.env";
          ExecCondition = "${accessHelper}/bin/uuremote-greeter-access condition";
          # Only these commands run as root; the network host stays unprivileged.
          ExecStartPre = "+${accessHelper}/bin/uuremote-greeter-access prepare";
          ExecStart = lockedHost;
          ExecStopPost = "+${accessHelper}/bin/uuremote-greeter-access cleanup";
          KillMode = "control-group";
          Restart = "on-failure";
          RestartSec = 5;
          TimeoutStartSec = cfg.greeter.timeout + 40;
          TimeoutStopSec = 20;
        };
      };
    };
  };
}
