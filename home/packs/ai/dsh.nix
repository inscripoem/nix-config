{ config, lib, pkgs, deepseek-harness, ... }:

let
  cfg = config.packs.ai;
  dshPkgs = deepseek-harness.packages.${pkgs.stdenv.hostPlatform.system};
  dshLegacyPkgs = deepseek-harness.legacyPackages.${pkgs.stdenv.hostPlatform.system};

  # Common bundle baseline for the web and desktop profiles. Keeping it in
  # one place avoids duplicated version/name fixes; each profile still has
  # its own list below so the two can diverge without copying the baseline.
  dshCommonBundles = with dshLegacyPkgs.bundles; [
    web-app
    experimental-auto-review
    experimental-agent-team-profile
    experimental-tool-worktree
    experimental-terminal-bundle
    experimental-session-search
    experimental-session-titles-bundle
    experimental-ralph-bundle
    subagent-codex
    better-sidebar
    context
  ];

  # Per-profile extension points. Currently identical; add or filter here
  # when the web and desktop bundle sets need to differ.
  dshWebBundles = dshCommonBundles;
  dshDesktopBundles = dshCommonBundles;

  # dsh-desktop-official: DeepSeek Harness desktop app, source-built for
  # Linux by the community deepseek-harness flake (dataelement's own
  # releases ship macOS/Windows only). It bundles the official runtime and
  # Web UI, so version bumps ride flake updates of that input.
  dshUpstream = dshPkgs.dsh-desktop-official;

  # Tray icon for the Linux patch applied in dshPkg below: upstream ships
  # tray.ico for Windows only and no icon at all in the Linux build, so reuse
  # the desktop-entry mark and rasterize it at build time.
  dshTrayIcon = pkgs.runCommand "dsh-tray-icon" {
    nativeBuildInputs = [ pkgs.librsvg ];
  } ''
    rsvg-convert -w 32 -h 32 ${../../../modules/nixos/desktop/icons/dsh.svg} -o $out
  '';

  # Upstream creates its tray — and the one-time first-close notice that
  # points at it — behind `process.platform === "win32"` in
  # resources/app/lib/main.js, so on Linux close means hide with no way back
  # to the window and no exit entry. Electron's StatusNotifierItem path works
  # on Linux (verified against a live DankMaterialShell watcher), so re-enable
  # upstream's own code instead of reimplementing it. The substitutions are
  # anchored: a bundle bump that moves one fails the build rather than
  # silently shipping a tray-less app.
  dshPkg =
    if !cfg.dsh.desktop.tray.enable then
      dshUpstream
    else
      dshUpstream.overrideAttrs (old: {
        postInstall = (old.postInstall or "") + ''
          main="$out/lib/dsh-desktop/resources/app/lib/main.js"
          substituteInPlace "$main" --replace-fail \
            'if (process.platform === "win32") try {' \
            'if (process.platform === "win32" || process.platform === "linux") try {'
          substituteInPlace "$main" --replace-fail \
            'join(process.resourcesPath, "tray.ico")' \
            'join(process.resourcesPath, process.platform === "linux" ? "tray.png" : "tray.ico")'
          substituteInPlace "$main" --replace-fail \
            'const backgroundNotice = process.platform === "win32" ?' \
            'const backgroundNotice = process.platform === "win32" || process.platform === "linux" ?'
          install -Dm644 ${dshTrayIcon} "$out/lib/dsh-desktop/resources/tray.png"
        '';
      });

  # Profile seed YAML: nixpkgs writers.writeYAML emits a "%YAML 1.1"
  # directive. Two consumers reject that header, so the seed generator's
  # writeYAML strips it for both:
  #   - pnpm 11 rejects it in pnpm-workspace.yaml with
  #     ERR_PNPM_INVALID_WORKSPACE_CONFIGURATION (the leading "---" it leaves
  #     behind is dropped too);
  #   - magpie's textual cordis.patch.yml parser (yetone/magpie
  #     internal/agent/dsh.go, dshParse) refuses any non-entry line before
  #     the list, so every profile/home patch must open with "---" or the
  #     entries themselves. Magpie's own writer emits no directive and dsh's
  #     YAML reader does not require one, so stripping is lossless.
  # Other profile YAMLs keep the original writer.
  dshWriters = pkgs.writers // {
    writeYAML = name: value:
      if name == "dsh-profile-pnpm-workspace.yaml" then
        pkgs.runCommand name { nativeBuildInputs = [ pkgs.gnused ]; } ''
          cp ${pkgs.writers.writeYAML name value} $out
          sed -i '/^%YAML /d' $out
          sed -i '1{/^---$/d}' $out
        ''
      else if builtins.match ".*cordis.patch.yml" name != null then
        pkgs.runCommand name { nativeBuildInputs = [ pkgs.gnused ]; } ''
          cp ${pkgs.writers.writeYAML name value} $out
          sed -i '/^%YAML /d' $out
        ''
      else
        pkgs.writers.writeYAML name value;
  };

  # Base dsh package for both the web service and the TUI preset. The
  # workspace-writer fix must be part of the package that generates the
  # profile templates; an explicit services.dsh.package would bypass it.
  dshBase = dshPkgs.dsh.override { writers = dshWriters; };

  # Bare dsh CLI (kernel), with the profile-workspace writer fix. Kept out
  # of home.packages on purpose: the frozen TUI preset below also ships
  # bin/dsh, and two packages providing bin/dsh collide in the Home Manager
  # profile. The preset is the PATH dsh; this bare CLI is what services.dsh
  # serves the user-state web profile with, so the service closure stays
  # free of the TUI bundle.
  dshCliPkg = dshBase;

  # The web API's Host/Origin fence must admit the MagicDNS authority that
  # Tailscale Serve forwards, but that name is machine/user state and must
  # not be recorded in the repo. Resolve it — and the tailscale0 interface
  # IPv4 — at service start and pass them to the dsh web command. The fence
  # matches port-less trustedHosts entries on any port. In tailscale bind
  # mode the web itself stays on loopback — dsh-pocket dials 127.0.0.1
  # unconditionally and upstream accepts only one --host — so the interface
  # IPv4 is exposed by dsh-web-forward.service and its Host no longer names
  # the listener's bind literal: it must be trusted explicitly. Resolution
  # retries for 60s, and the unit's Restart=on-failure keeps retrying
  # across tailscale restarts.
  dshWebEntry =
    let
      extraTrustedHost =
        if cfg.dsh.web.bind == "tailscale" then '' --trusted-host "$ip"'' else "";
    in
    pkgs.writeShellScript "dsh-web-entry" ''
      set -eu
      host=
      ip=
      i=0
      while [ "$i" -lt 30 ]; do
        status=$(${pkgs.tailscale}/bin/tailscale status --json 2>/dev/null || true)
        if [ -z "$host" ]; then
          host=$(printf '%s' "$status" | ${pkgs.jq}/bin/jq -r '.Self.DNSName // empty' 2>/dev/null \
            | ${pkgs.gnused}/bin/sed 's/\.$//')
        fi
        if [ -z "$ip" ]; then
          ip=$(printf '%s' "$status" | ${pkgs.jq}/bin/jq -r '.Self.TailscaleIPs[0] // empty' 2>/dev/null)
        fi
        if [ -n "$host" ] && [ -n "$ip" ]; then
          break
        fi
        i=$((i + 1))
        ${pkgs.coreutils}/bin/sleep 2
      done
      if [ -z "$host" ]; then
        echo "dsh-web: Tailscale MagicDNS name unavailable" >&2
        exit 1
      fi
      if [ -z "$ip" ]; then
        echo "dsh-web: Tailscale interface IPv4 unavailable" >&2
        exit 1
      fi
      exec ${lib.getExe config.services.dsh.package} \
        --profile ${config.services.dsh.profile} \
        --no-open \
        --host ${config.services.dsh.listenAddress} \
        --port ${toString config.services.dsh.port} \
        --trusted-host "$host"${extraTrustedHost}
    '';

  # tailscale bind mode: the web stays on loopback, so tailnet reachability
  # is a socat forwarder bound to the interface IPv4 resolved at start —
  # same 60s resolve-retry, same Restart=on-failure. A tailnet that
  # re-issues a different IPv4 needs `systemctl --user restart
  # dsh-web-forward`.
  dshForwardEntry = pkgs.writeShellScript "dsh-web-forward-entry" ''
    set -eu
    ip=
    i=0
    while [ "$i" -lt 30 ]; do
      ip=$(printf '%s' "$(${pkgs.tailscale}/bin/tailscale status --json 2>/dev/null || true)" \
        | ${pkgs.jq}/bin/jq -r '.Self.TailscaleIPs[0] // empty' 2>/dev/null)
      if [ -n "$ip" ]; then
        break
      fi
      i=$((i + 1))
      ${pkgs.coreutils}/bin/sleep 2
    done
    if [ -z "$ip" ]; then
      echo "dsh-web-forward: Tailscale interface IPv4 unavailable" >&2
      exit 1
    fi
    exec ${pkgs.socat}/bin/socat \
      "TCP4-LISTEN:${toString config.services.dsh.port},bind=$ip,fork,reuseaddr" \
      "TCP4:127.0.0.1:${toString config.services.dsh.port}"
  '';

  # Frozen TUI composition — kernel and TUI bundle assembled in one hoisted
  # node_modules tree, so the two-copy structure behind the live TUI crash
  # (store kernel + npm TUI copy) is gone by construction. Decision record
  # (2026-11-04): the former npm delegating launcher (dsh-tui-launcher) is
  # removed; the TUI now follows flake updates instead of its own /update.
  # Accepted costs: no claude-agent-sdk peer in the frozen tree, and
  # hand-installed plugins in the managed nix-tui profile are restored by
  # the preset's seed wrapper on every launch — experimental plugins belong
  # to the user-state desktop/web profiles, never to nix-tui.
  #
  # Orca's global hook patch inserts @deepseek-ai/dsh-hooks-claude-code into
  # every profile; the managed nix-tui profile has no profile-level
  # node_modules, so the bridge is added to the preset's composed tree via a
  # minimal bundle instead of a hand-installed profile plugin.
  dshScope = pkgs.extend deepseek-harness.overlays.default;
  dshOrcaHooksBundle = dshScope.dsh.callPackage ../../../pkgs/dsh-orca-hooks.nix { };
  dshTuiPkg = dshBase.override {
    writers = dshWriters;
    pname = "dsh-tui";
    defaultBundles = [ dshLegacyPkgs.bundles.headless ];
    defaultProfile = "nix-tui";
    profiles = {
      tui = {
        requiresTui = true;
        bundles = [ dshOrcaHooksBundle ];
        # Magpie manages this profile's model providers and edits it at
        # runtime. Managed mode would restore the declared patch on every
        # launch, so the TUI profile is mutable: Nix seeds it once, then
        # Magpie's edits persist. Provider/model settings are user state
        # under ~/.dsh/profiles/nix-tui; back that directory up before
        # reseeding. The cost is that later preset changes no longer
        # auto-apply; re-seed by removing the profile.
        mode = "mutable";
      };
    };
  };

  # Orca's dsh contract is hardcoded in its agent table (detectCmd
  # `dsh-tui`, required `dsh`, launchCmd `dsh-tui .`) and a command override
  # only changes the launch line, not detection. This adapter exposes the
  # frozen preset under the name Orca probes and maps `dsh-tui` to
  # `dsh nix-tui`. The trailing "." is Orca's workspace marker from the old
  # npm launcher; the preset's TUI treats a positional "." as the initial
  # prompt, so it is dropped here — Orca already sets the terminal cwd and
  # injects the real task over stdin after startup. No bootstrap or update
  # logic is reintroduced.
  dshTuiEntry = pkgs.writeShellScriptBin "dsh-tui" ''
    args=()
    for arg in "$@"; do
      [ "$arg" = "." ] || args+=("$arg")
    done
    exec ${dshTuiPkg}/bin/dsh nix-tui "''${args[@]}"
  '';
in
{
  imports = [ deepseek-harness.homeModules.default ];

  options.packs.ai.dsh = {
    # Frozen TUI preset: bin/dsh (default profile nix-tui) plus the bin/dsh-tui
    # wrapper Orca probes for. One unit on purpose — the preset and the bare
    # kernel both provide bin/dsh, so they can never be installed separately.
    tui.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        frozen dsh TUI preset (the only PATH dsh, and the entry Orca detects);
        pairs with packs.ai.orca
      '';
    };

    # dsh-desktop-official Electron app — tray, notifications, phone pairing,
    # PPT mode. Same "bring your own agent" family as orca/workbuddy. Useless
    # on headless hosts; keep it off there to keep the Electron closure out.
    desktop.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "dsh (DeepSeek Harness) desktop Electron app";
    };

    # The Linux build of the desktop app hides its window on close and, with
    # no tray, offers no way back to it and no exit entry. dshPkg re-enables
    # upstream's own tray implementation, so this is on by default; turning it
    # off falls back to the unmodified upstream package (a different store
    # path, so it rebuilds).
    desktop.tray.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "expose the dsh desktop tray on Linux (DBus StatusNotifierItem)";
    };

    # Home Manager web service on :3080 so DSH_HOME stays ~/.dsh. The NixOS
    # services.dsh module is not used here: it runs from /var/lib/dsh as a
    # DynamicUser with ProtectHome=true, which cannot read ~/.dsh.
    web.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "dsh web service (Home Manager user unit)";
    };

    # loopback: bind 127.0.0.1, front it with Tailscale Serve (briefcase).
    # tailscale: the web still binds loopback — dsh-pocket dials 127.0.0.1
    # unconditionally, and upstream accepts only one concrete --host — while
    # dsh-web-forward.service binds the interface IPv4 resolved at start and
    # forwards to it; the host firewall gates reachability (picobox).
    web.bind = lib.mkOption {
      type = lib.types.enum [ "loopback" "tailscale" ];
      default = "loopback";
      description = "what serves the port: the web on loopback alone, or a forwarder exposing the resolved tailscale0 IPv4";
    };
  };

  config = lib.mkMerge [
    # Frozen TUI preset — the only PATH dsh (bin/dsh from the preset,
    # bin/dsh-tui from the Orca adapter). The bare kernel below is the web
    # service's composition base and deliberately never lands in
    # home.packages: it also provides bin/dsh and would collide.
    (lib.mkIf cfg.dsh.tui.enable {
      home.packages = [
        dshTuiPkg
        dshTuiEntry
      ];
    })

    # Desktop app: keep the official Electron package with the Linux tray
    # patch, but point it at a declared mutable nix-desktop profile. The
    # app reads nix-profile.json, runs the profile seeder, and sets
    # DSH_NIX_DESKTOP_PROFILE/_MODE before startup. The old app-managed
    # desktop profile is left untouched for rollback; user plugins and
    # settings live under ~/.dsh/profiles/nix-desktop, outside git.
    (lib.mkIf cfg.dsh.desktop.enable {
      programs.dsh.desktop = {
        enable = true;
        package = dshPkg;
        profile = "nix-desktop";
      };

      programs.dsh.profiles.desktop = {
        bundles = dshDesktopBundles;
        mode = "mutable";
      };
    })

    # Local web entry: a Home Manager user service so DSH_HOME stays
    # ~/.dsh. The served profile is the mutable nix-web skeleton below;
    # its provider settings and dshmarket installs live under
    # ~/.dsh/profiles/nix-web, outside git. The old user-state web profile
    # was migrated and removed. The NixOS services.dsh module is not
    # used here: it runs from /var/lib/dsh as a DynamicUser with
    # ProtectHome=true, which cannot read ~/.dsh. web.bind decides the
    # listening story: loopback leaves reachability to Tailscale Serve,
    # tailscale to dsh-web-forward plus the host firewall on tailscale0.
    #
    # Composed web service package: services.dsh.package defaults to a
    # package composed from this bare kernel plus the declared profiles.
    # Setting services.dsh.package explicitly would bypass that
    # composition and serve the bare CLI without the profile bundles.
    (lib.mkIf cfg.dsh.web.enable {
      programs.dsh.package = dshCliPkg;

      services.dsh = {
        enable = true;
        profile = "nix-web";
        profiles.web = {
          # Every compatible bundle that desktop and the flake both ship
          # under the same package (11 declared; base is added by the
          # module, making 12 same-package entries, and the bare dsh
          # default adds headless). The flake's billion-context 0.2.27
          # requires dsh <0.2.1 and is skipped by the rc.3 kernel, so the
          # desktop-compatible 0.1.208 is installed as user state instead.
          # The flake's experimental market bundle is intentionally absent:
          # upstream ships an empty index client, while the desktop uses
          # dshmarket's community catalog. dshmarket is installed as user
          # state after the first seed. Orca's hook bundle is absent too:
          # this profile is never launched by Orca, and the hook warning
          # is harmless.
          #
          # Mutable: Nix seeds the profile once; runtime provider settings
          # and plugin installs persist. Later bundle-list changes require
          # backing up and removing ~/.dsh/profiles/nix-web.
          bundles = dshWebBundles;
          mode = "mutable";
        };
        # The web always binds loopback (dsh-pocket dials 127.0.0.1
        # unconditionally); tailscale bind mode only adds the forwarder.
        listenAddress = "127.0.0.1";
        port = 3080;
      };

      # The module generates the web service's ExecStart; replace only the
      # command so the runtime-resolved Tailscale authority reaches DSH.
      systemd.user.services.dsh-web.Service.ExecStart =
        lib.mkForce [ "${dshWebEntry}" ];
    })

    # tailscale bind mode: expose the loopback web to the tailnet through a
    # forwarder bound to the resolved interface IPv4 (see dshForwardEntry).
    (lib.mkIf (cfg.dsh.web.enable && cfg.dsh.web.bind == "tailscale") {
      systemd.user.services.dsh-web-forward = {
        Unit = {
          Description = "dsh web tailscale0 forwarder";
          After = [ "dsh-web.service" ];
        };
        Service = {
          ExecStart = "${dshForwardEntry}";
          Restart = "on-failure";
          RestartSec = "2s";
        };
        Install.WantedBy = [ "default.target" ];
      };
    })
  ];
}