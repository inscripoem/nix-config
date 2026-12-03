{ config, lib, pkgs, ... }:

let
  cfg = config.packs.ai;
in
{
  options.packs.ai.magpie = {
    # Opt-in extra: magpie — provider/model switcher for every agent via a
    # local translating gateway on 127.0.0.1:3425. Self-packaged from
    # upstream release binaries; update track is update-versions.sh. It and
    # cc-switch below both rewrite the agent config files they manage
    # (~/.claude/settings.json, ~/.codex/config.toml) — let only one of them
    # switch providers on a given host, or the last writer wins.
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "magpie agent-model switcher, opt-in per host";
    };

    # Headless hosts take the terminal build and run the gateway from
    # systemd instead of a tray. Mutually exclusive with `enable` in
    # practice: the tray build is a GUI process that needs a desktop session,
    # this one refuses to touch one.
    headless = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "run the magpie gateway headless as a systemd user service";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf (cfg.magpie.enable && pkgs.stdenv.hostPlatform.isLinux) {
      home.packages = [ pkgs.magpie ];

      # XDG autostart of `magpie tray` — the windowless app process that
      # hosts the translating gateway on 127.0.0.1:3425; the window only
      # opens on demand from that same instance. Verified 2026-10-27: any
      # later `magpie` launch probes the gateway first and defers (exit 0,
      # no second process), so tray-at-login never races the GUI and two
      # gateways cannot coexist. Do NOT reach for `magpie autostart on` /
      # `magpie daemon install`: both write ~/.config or a unit imperatively
      # and bake the then-current store path into Exec (same failure mode as
      # workbuddy's setLoginItemSettings below). Tray registration ordering
      # after DMS comes free from the global app-@autostart drop-in in
      # home/desktop/niri/default.nix.
      xdg.configFile."autostart/magpie-tray.desktop".text = ''
        [Desktop Entry]
        Type=Application
        Name=magpie tray
        Exec=${pkgs.magpie}/bin/magpie tray
        Icon=magpie
        Terminal=false
      '';

      # magpie self-registers its magpie:// scheme by rewriting
      # ~/.local/share/applications/magpie.desktop on every fresh launch,
      # exec'ing its own raw ELF path; that user-dir copy shadows the package
      # entry, and the DMS launcher reads user-dir first. Take the file over
      # declaratively so every switch refreshes the store path, and let
      # magpie's rewrites lose: a plain write through the HM symlink hits the
      # read-only store, and a rename-style atomic write only replaces the
      # symlink with a bare-Exec copy — harmless since the ELF carries
      # RUNPATH and is bare-executable (see pkgs/magpie.nix).
      xdg.dataFile."applications/magpie.desktop" = {
        source = "${pkgs.magpie}/share/applications/magpie.desktop";
        force = true;
      };
    })

    # Headless is not `tray` under another name: the tray subcommand only
    # exists in the GUI build, which needs a display server. The terminal
    # build replaces it, and the gateway comes up from a user unit.
    #
    # `magpie serve` does not exist on either build. The headless entry point
    # is `magpie web --no-open --gateway`, whose own help text names this use
    # case ("no desktop needed: WSL, a server over SSH"). Verified 2026-12-04
    # on picobox with no DISPLAY: the gateway answered on 3425 and the process
    # held ~3.3 MB RSS. The terminal build has no GTK/WebKit linkage, which is
    # why this branch installs `magpie.cli` (94 MiB) instead of the default
    # `out` (957 MiB).
    (lib.mkIf (cfg.magpie.headless && pkgs.stdenv.hostPlatform.isLinux) {
      home.packages = [ pkgs.magpie.cli ];

      systemd.user.services.magpie-gateway = {
        Unit = {
          Description = "magpie translating gateway";
          # No `After = [ "default.target" ]`: paired with
          # WantedBy=default.target that is an ordering cycle, and systemd
          # resolves it by silently deleting a queued job instead of failing.
        };
        Service = {
          ExecStart = "${pkgs.magpie.cli}/bin/magpie web --no-open --gateway --addr 127.0.0.1:3425";
          Restart = "on-failure";
          RestartSec = 5;
        };
        Install.WantedBy = [ "default.target" ];
      };
    })
  ];
}
