{ config, lib, pkgs, llm-agents, passwordStore, ... }:

let
  cfg = config.packs.ai;
  agentPkgs = llm-agents.packages.${pkgs.stdenv.hostPlatform.system};

  # Single-copy rule (same as workbuddyPkg): home.packages and the
  # autostart desktop file must resolve to one derivation. The build
  # logic — the asar patches, the autostart wrapper and its desktop
  # template — lives in pkgs/orca.nix; version bumps ride
  # llm-agents flake updates, no update-versions.sh section needed.
  orcaPkg = pkgs.callPackage ../../../pkgs/orca.nix {
    orca = agentPkgs.orca;
    inherit passwordStore;
    # A serve-only host does not need tray or silent-start behavior.
    enableDesktopPatch = cfg.orca.enable;
  };
in
{
  options.packs.ai.orca = {
    # Opt-in extra: Orca (onorca.dev), Stably AI's open-source Agent
    # Development Environment — orchestrates parallel CLI agents, each in
    # its own git worktree. Same "bring your own agent" model as the CLIs
    # above, so it belongs in this pack rather than desktop.editors-gui.
    # Taken from the llm-agents input (deb-based build); version bumps ride
    # flake updates instead of update-versions.sh. The Linux desktop build
    # carries local asar patches (upstream gates all tray plumbing on win32/darwin):
    # close-to-tray and the silent-start env gate; their regex anchors live
    # in pkgs/orca-patch.py and fail the build when an llm-agents update
    # refactors one of the patched sites.
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "orca agentic desktop app (Stably AI), opt-in per host";
    };

    # Autostart orca silently to tray at login (Linux): an XDG autostart
    # entry runs bin/orca-autostart, which sets ORCA_SILENT_START=1 for the
    # asar gate — no window, daemon and tray up, agents one tray-click away.
    # Ordered after dms.service by the app-@autostart drop-in
    # (home/desktop/niri/default.nix), so
    # the tray icon registers against a live StatusNotifierWatcher.
    autostart = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "autostart orca silently to tray at login (Linux only)";
    };

    # Headless serve mode: `orca serve` as a systemd user service, so remote
    # clients (the desktop app, the bundled web UI, a phone) pair over the
    # network instead of sharing this host's desktop session. Verified
    # 2026-12-04 on picobox with no DISPLAY and no Xvfb: the service comes up
    # in ~5s, prints a pairing link, and serves the web client at
    # <endpoint>/web-index.html. Agent-free browser tabs work too, through
    # `orca tab create --headless` (in-process Chromium, no window, no CDP
    # screencast) and `orca snapshot` (accessibility tree, not pixels).
    serve = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "run orca serve as a systemd user service (headless host)";
      };

      # Orca binds 0.0.0.0 when --bind is omitted, and that default is the
      # one we keep: a loopback listener strands every paired client as soon
      # as the unit restarts, and the recovery path (`orca pair`) silently
      # widens the sockets back to all interfaces anyway. Reachability is the
      # firewall's job — open this port only on a trusted interface.
      bind = lib.mkOption {
        type = lib.types.str;
        default = "0.0.0.0";
        description = "address literal passed to orca serve --bind";
      };

      port = lib.mkOption {
        type = lib.types.port;
        default = 6768;
        description = "TCP port for the orca serve listener";
      };
    };
  };

  config = lib.mkMerge [
    (lib.mkIf (cfg.orca.enable || cfg.orca.serve.enable) {
      home.packages = [ orcaPkg ];
    })

    (lib.mkIf (cfg.orca.enable && cfg.orca.autostart && pkgs.stdenv.hostPlatform.isLinux) {
      # Same single-copy rule as workbuddy's autostart entry
      # (ai/workbuddy.nix): point autostart at the patched derivation's template instead
      # of referencing a store path that GC would orphan after an update.
      xdg.configFile."autostart/orca-ide.desktop".source =
        "${orcaPkg}/share/orca/orca-autostart.desktop";
    })

    (lib.mkIf (cfg.orca.serve.enable && pkgs.stdenv.hostPlatform.isLinux) {
      systemd.user.services.orca-serve = {
        Unit = {
          Description = "Orca agent runtime server";
          # Only hosts that enable packs.headless-keyring define this unit.
          # Wants (not Requires) keeps serve usable on hosts without it;
          # Orca then falls back to refusing Antigravity account changes.
          Wants = [ "headless-keyring.service" ];
          After = [ "headless-keyring.service" ];
          # No `After = [ "default.target" ]` here. Paired with
          # WantedBy=default.target it forms an ordering cycle, and systemd
          # resolves that by deleting one of the queued jobs without failing
          # — observed 2026-12-01 on Arch, where openbox silently never
          # started. Nothing in the runtime needs network-online ahead of
          # time; the listener binds as soon as it is up.
        };
        Service = {
          # Orca resolves gdbus and secret-tool by name from PATH when it
          # talks to the Secret Service (Antigravity account switching,
          # Cursor logins). Prepend them without dropping the inherited
          # toolchain PATH; Orca's launcher only appends its own tools.
          ExecStart = "${pkgs.writeShellScript "orca-serve" ''
            export PATH=${lib.makeBinPath [ pkgs.glib pkgs.libsecret ]}:$PATH
            exec ${orcaPkg}/bin/orca serve --port ${
              toString cfg.orca.serve.port
            } --bind ${cfg.orca.serve.bind}
          ''}";
          # Telemetry is on by default upstream; this host has no reason to
          # phone home from a gateway that only runs local agents.
          Environment = [ "DO_NOT_TRACK=1" ];
          # serve exits 3 when the port is taken by another Orca; a restart
          # loop is what we want there, so the listener recovers on its own
          # once the stale process is gone.
          Restart = "on-failure";
          RestartSec = 5;
        };
        Install.WantedBy = [ "default.target" ];
      };
    })
  ];
}
