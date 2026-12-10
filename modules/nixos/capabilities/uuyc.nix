{
  config,
  lib,
  pkgs,
  vars,
  ...
}:

let
  cfg = config.modules.capabilities.uuyc;
  package = import ../../../pkgs/uuyc.nix { inherit pkgs; };
  payload = "${package}/opt/uuyc";
  logRules = mode: owner: component: [
    "d /opt/uuyc/log/${component}     ${mode} ${owner} root -"
    "d /opt/uuyc/log/${component}/log ${mode} ${owner} root -"
  ];
in
{
  options.modules.capabilities.uuyc.enable = lib.mkEnableOption "NetEase UU Remote";

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ package ];
    environment.pathsToLink = [
      "/opt/uuyc"
      "/lib/uuyc"
    ];

    systemd.tmpfiles.rules = [
      "d /opt/uuyc 0755 root root -"
      "d /opt/uuyc/log 0755 root root -"
      "L /opt/uuyc/lib     - - - - /run/current-system/sw/opt/uuyc/lib"
      "L /opt/uuyc/libexec - - - - /run/current-system/sw/opt/uuyc/libexec"
      "L /opt/uuyc/plugins - - - - /run/current-system/sw/opt/uuyc/plugins"
      "L /opt/uuyc/share   - - - - /run/current-system/sw/opt/uuyc/share"
      "L /usr/lib/uuyc     - - - - /run/current-system/sw/lib/uuyc"
      "d /var/lib/Netease/uuyc              0755 root root -"
      "d /var/lib/Netease/uuyc/cache        0700 root root -"
      "d /var/lib/Netease/uuyc/ftp_metadata :0700 root root -"
      "C /var/lib/Netease/uuyc/install_config.ini 0644 root root - ${package}/lib/uuyc/install_config.ini"
    ]
    ++ lib.concatMap (logRules "0755" "root") [
      "healthd"
      "server"
      "service"
    ]
    ++ lib.concatMap (logRules "0700" vars.username) [
      "client"
      "launcher"
      "upgrade"
      "uuyc-cli"
      "webview_host"
      "wow_helper_plugin"
    ];

    # UU derives its config, setup and log directories from /proc/self/exe.
    # Bind the executables under a real installation directory for those writes.
    systemd.mounts = [
      {
        description = "UU Remote executables";
        what = "${payload}/bin";
        where = "/opt/uuyc/bin";
        type = "none";
        options = "bind,ro";
        mountConfig.LazyUnmount = true;
      }
    ];

    systemd.sockets.uuyc = {
      description = "UU Remote control socket";
      wantedBy = [ "sockets.target" ];
      requires = [ "opt-uuyc-bin.mount" ];
      after = [ "opt-uuyc-bin.mount" ];
      socketConfig = {
        ListenStream = "/run/uuyc-control.sock";
        SocketMode = "0600";
        # Keep the vendor's root ownership and grant only the desktop UID
        # access, including an already-running graphical session.
        ExecStartPost = "${pkgs.acl}/bin/setfacl -m u:${vars.username}:rw /run/uuyc-control.sock";
        RemoveOnStop = true;
      };
    };

    systemd.services.uuyc = {
      description = "UU Remote server supervisor";
      requires = [ "uuyc.socket" ];
      after = [
        "uuyc.socket"
        "systemd-user-sessions.service"
      ];
      path = [
        pkgs.dbus
        pkgs.util-linux
      ];
      environment = {
        LD_LIBRARY_PATH = "/opt/uuyc/lib";
        PIPEWIRE_MODULE_DIR = "${payload}/lib/pipewire-0.3";
        PIPEWIRE_CONFIG_PREFIX = "${payload}/share/pipewire";
        SPA_PLUGIN_DIR = "${payload}/lib/spa-0.2";
      };
      unitConfig = {
        StartLimitIntervalSec = 60;
        StartLimitBurst = 5;
      };
      script = ''
        exec /opt/uuyc/bin/uuyc_service
      '';
      serviceConfig = {
        # The supervisor calls /usr/bin/systemd-run. Give only this service
        # the system profile's tools at that path.
        BindReadOnlyPaths = [ "/run/current-system/sw/bin:/usr/bin" ];
        Sockets = "uuyc.socket";
        RuntimeDirectory = "uuyc";
        RuntimeDirectoryMode = "0700";
        RuntimeDirectoryPreserve = "restart";
        Restart = "on-failure";
        RestartSec = 2;
        TimeoutStopSec = 15;
        KillMode = "mixed";
      };
    };

    systemd.user.services.uuyc-gui = {
      description = "UU Remote for the current graphical session";
      after = [ "graphical-session.target" ];
      partOf = [ "graphical-session.target" ];
      bindsTo = [ "graphical-session.target" ];
      script = ''
        exec ${package}/bin/uuyc ''${UUYC_GUI_ARGUMENTS:+"$UUYC_GUI_ARGUMENTS"}
      '';
      serviceConfig = {
        Restart = "on-failure";
        RestartSec = 2;
        TimeoutStopSec = 15;
      };
    };
  };
}
