{ config, lib, pkgs, ... }:

let
  cfg = config.packs.ai;

  # Prints the management page link that works from another machine. At
  # startup magpie announces one URL per interface (loopback, LAN, each
  # container bridge, tailnet) and the key lives only in that journal line.
  # Default picks the tailnet one; pass an address to pick the LAN one or
  # to rewrite the host: `mlink 192.168.0.120`.
  magpieLink = pkgs.writeShellScriptBin "magpie-link" ''
    set -eu
    links="$(journalctl --user -u magpie-gateway -n 500 --no-pager 2>/dev/null \
      | grep -oE 'https?://[^ ]*[?&]k=[A-Za-z0-9._~-]+' || true)"
    if [ -z "$links" ]; then
      echo "magpie-link: no page link in the magpie-gateway journal" >&2
      exit 1
    fi
    want="''${1-}"
    if [ -z "$want" ]; then
      want="$(tailscale ip -4 2>/dev/null | head -1 || true)"
    fi
    link=""
    if [ -n "$want" ]; then
      link="$(printf '%s\n' "$links" | grep -F "//$want:" | tail -1 || true)"
      # Not announced on that interface: swap the authority of the last URL.
      if [ -z "$link" ]; then
        link="$(printf '%s\n' "$links" | tail -1)"
        if [[ $link =~ ^(https?://)[^/:]+(:[0-9]+)?(/.*)$ ]]; then
          link="''${BASH_REMATCH[1]}$want''${BASH_REMATCH[2]-}''${BASH_REMATCH[3]}"
        fi
      fi
    fi
    printf '%s\n' "''${link:-$(printf '%s\n' "$links" | tail -1)}"
  '';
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

    # Where the management page listens. All interfaces by default, matching
    # orca serve: the page is the only way to review providers from another
    # machine, and a loopback listener would need a hand-rolled tunnel for
    # that. Reachability is the firewall's job — see the tailscale0 port rule
    # in hosts/picobox/default.nix. Note what the page can do: it reads and
    # rewrites provider keys, so it must never be reachable from an untrusted
    # network.
    #
    # This is the PAGE port, not the gateway port. Only `--gateway` mode makes
    # `--addr` the gateway address; in full-UI mode the gateway keeps its own
    # port (3425) on loopback and the page proxies to it. Setting both to 3425
    # makes the page collide with the gateway it is trying to start and report
    # "端口 3425 被其他程序占用" — verified on picobox 2026-12-04.
    webAddr = lib.mkOption {
      type = lib.types.str;
      default = "0.0.0.0:3426";
      description = "host:port for the magpie management page";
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
    # build replaces it, and the gateway plus its management page come up
    # from a user unit.
    #
    # `magpie serve` does not exist on either build. The headless entry point
    # is `magpie web`, whose own help text names this use case ("no desktop
    # needed: WSL, a server over SSH"). Without `--gateway` the page keeps
    # the Agents / Sessions / Library views, which is what makes it usable as
    # the management UI; the gateway is served either way. `--no-open` stops
    # it from shelling out to a browser that does not exist here.
    # Verified 2026-12-04 on picobox: binds with no DISPLAY, ~3.3 MB RSS in
    # gateway mode. The terminal build has no GTK/WebKit linkage, which is
    # why this branch installs `magpie.cli` (94 MiB) instead of the default
    # `out` (957 MiB).
    (lib.mkIf (cfg.magpie.headless && pkgs.stdenv.hostPlatform.isLinux) {
      home.packages = [ pkgs.magpie.cli magpieLink ];

      # `mlink` prints the current page link; `mlink <addr>` swaps in a
      # different host for the 0.0.0.0 the page is bound to.
      programs.zsh.shellAliases.mlink = "magpie-link";
      programs.bash.shellAliases.mlink = "magpie-link";
      programs.fish.shellAliases.mlink = "magpie-link";

      systemd.user.services.magpie-gateway = {
        Unit = {
          Description = "magpie gateway and management page";
          # No `After = [ "default.target" ]`: paired with
          # WantedBy=default.target that is an ordering cycle, and systemd
          # resolves it by silently deleting a queued job instead of failing.
        };
        Service = {
          ExecStart = "${pkgs.magpie.cli}/bin/magpie web --no-open --addr ${cfg.magpie.webAddr}";
          # Each run mints a fresh page key unless MAGPIE_WEB_KEY pins one.
          # The file is optional (`-`), lives outside this repo because the
          # value is a secret, and keeps the same link across restarts:
          #   printf 'MAGPIE_WEB_KEY=%s\n' "$(openssl rand -base64 24 | tr -d '/+=' | cut -c1-24)" \
          #     > ~/.config/magpie/web-key.env && chmod 600 ~/.config/magpie/web-key.env
          EnvironmentFile = [ "-${config.home.homeDirectory}/.config/magpie/web-key.env" ];
          Restart = "on-failure";
          RestartSec = 5;
        };
        Install.WantedBy = [ "default.target" ];
      };
    })
  ];
}
