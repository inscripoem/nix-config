{
  description = "A simple NixOS flake";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    
    # home-manager, used for managing user configuration
    home-manager = {
      url = "github:nix-community/home-manager";
      # The `follows` keyword in inputs is used for inheritance.
      # Here, `inputs.nixpkgs` of home-manager is kept consistent with
      # the `inputs.nixpkgs` of the current flake,
      # to avoid problems caused by different versions of nixpkgs.
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # nix-darwin - macOS host management (darwinConfigurations output).
    # Uses the same nixpkgs pin. Phase 1 leaves both Home Manager and the
    # existing Lix installation outside nix-darwin's ownership boundary.
    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    
    plasma-manager = {
      url = "github:nix-community/plasma-manager";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # nix-index-database - weekly prebuilt nix-index databases. The home
    # module swaps programs.nix-index.package for a database-carrying
    # wrapper and adds comma (`, cmd` runs software without installing),
    # so no local `nix-index` full scan is ever needed; the database
    # refreshes with flake update. Wired in home/core/nix-index.nix.
    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Upstream's userscan package recipe; updated with `nix flake update`.
    fc-userscan-src = {
      url = "tarball+https://codeload.github.com/flyingcircusio/fc-nixos/tar.gz/refs/heads/fc-26.11-dev";
      flake = false;
    };

    # Unofficial UU host for niri. Keep the reviewed v0.2.83 commit fixed;
    # review new releases and the local TLS patch before changing this URL.
    # The capability consumes upstream's package and module directly.
    uu-remote-linux = {
      url = "tarball+https://codeload.github.com/VallierDev/uu-remote-linux/tar.gz/b12b36487953998fbbf2ab739baddee758293965";
      flake = false;
    };

    # AI coding agents (claude-code, codex, opencode, antigravity-cli, rtk, ...).
    # Intentionally NOT following our nixpkgs: upstream pins its own
    # nixpkgs-unstable to guarantee binary-cache hits via cache.numtide.com.
    llm-agents.url = "github:numtide/llm-agents.nix";

    # Hermes Agent (Nous Research) upstream flake. Also pins its own nixpkgs
    # (no follows). No binary cache, but releases land here the moment
    # upstream cuts them — no waiting on llm-agents packaging.
    hermes-agent.url = "github:NousResearch/hermes-agent";

    # fcitx5-vinput - voice input addon for fcitx5 (local sherpa-onnx or
    # cloud ASR + LLM post-processing). NOT following our nixpkgs: upstream
    # pins nixos-unstable and publishes prebuilt results to
    # fcitx5-vinput.cachix.org keyed on that pin; following ours would force
    # a local sherpa-onnx rebuild on every unrelated bump.
    fcitx5-vinput.url = "github:xifan2333/fcitx5-vinput";

    # deepseek-harness - DeepSeek Harness (dsh) community packaging: CLI,
    # dsh-desktop-official Electron app (dataelement's own releases ship
    # macOS/Windows only), NixOS/HM modules. NOT following our nixpkgs:
    # upstream pins nixpkgs-unstable and publishes prebuilt results to
    # deepseek-harness-nix.cachix.org keyed on that pin.
    #
    # Pin the last 0.2.1-rc.3 revision: the TUI (0.18.0) still validates
    # against 0.2.1-rc.5, and the flake's alpha.3 override only raises the
    # bundle's dshEngines gate ("upstream peer ranges still stop at
    # 0.2.1-rc.5"), not the TUI runtime. Running the TUI against alpha.3
    # hits a turn error ("Cannot read properties of undefined"), reproduced
    # without the Orca hook. Update this pin once the upstream TUI peer
    # range and runtime cover 0.2.2.
    deepseek-harness.url = "github:moraxyc/deepseek-harness.nix/29f45376c7200a3869b4a8e1525307b6e26fb240";

    zen-browser = {
      url = "github:0xc000022070/zen-browser-flake";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };

    # artcraft - storytold Craft App Suite (photocraft, vectorcraft, ...).
    # Community packaging (Devitek) of the prebuilt release tarballs; its
    # repo auto-tracks upstream releases hourly, so a flake update picks up
    # whatever is newest. Follows our nixpkgs: the packages are
    # autoPatchelf wrappers, not builds keyed to a foreign pin.
    artcraft = {
      url = "github:Devitek/artcraft-nixos";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # netcatty - Netcatty SSH/SFTP workspace client, packaged by upstream
    # itself (AppImage extract + FHS wrap; x86_64/aarch64 linux only).
    # Upstream CI bumps nix/release.nix on every release, so a flake update
    # tracks the latest version with no per-package update script — version
    # and hashes stay upstream-owned. Follows our nixpkgs: the package is a
    # fetchurl + appimageTools wrapper, not a build keyed to a foreign pin.
    # Their package.nix still calls appimageTools.extractType2 (deprecated
    # alias in our pin), so the lib/nixosModules.nix overlay aliases it back
    # to extract to keep host evals warning-free; the shim self-retires once
    # upstream moves to the new API (callPackage drops unneeded overrides).
    # Exposed as pkgs.netcatty there too (HM sharedModules can't consume
    # flake inputs), consumed as an opt-in pack member in
    # home/packs/remote.nix.
    netcatty = {
      url = "github:binaricat/Netcatty";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # niri - scrollable-tiling Wayland compositor
    niri = {
      url = "github:sodiboo/niri-flake";
      inputs.nixpkgs.follows = "nixpkgs";
      # The niri-flake repo is effectively abandoned: its auto-update bot
      # stopped 2026-08-04 when nixpkgs removed libdisplay-info 0.2 (see
      # niriCompatOverlay in outputs/default.nix), and its lock has been
      # frozen at the 2026-08-02 compositor ever since. The module is
      # frozen but functional; the compositor itself moved 187 commits
      # (incl. a batch of PipeWire screencast fixes). Feed it upstream
      # main ourselves so `flake update` actually rolls niri.
      inputs.niri-unstable.follows = "niri-unstable";
    };

    # See the niri comment above.
    niri-unstable.url = "github:niri-wm/niri/main";

    # colmena - remote deployment tool for NixOS
    colmena = {
      url = "github:zhaofengli/colmena";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # deploy-rs - simple rsync-based NixOS deployment
    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # sops-nix - declarative secret management via SOPS (age-encrypted
    # files decrypted at activation to /run/secrets). Used for WiFi PSKs
    # and other host secrets that must not enter the Nix store or git
    # history. See docs/secrets.md.
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # rime-wanxiang: track upstream directly for latest schemas/dicts.
    # flake = false means we treat this as a plain source tree (not a flake).
    rime-wanxiang = {
      url = "github:amzxyz/rime_wanxiang/wanxiang";
      flake = false;
    };

    impermanence.url = "github:nix-community/impermanence";

    # nix-flatpak - declarative Flatpak package management
    nix-flatpak.url = "github:gmodena/nix-flatpak/v0.8.0";

    # anime game launchers (原神/星铁/绝区零)
    aagl = {
      url = "github:ezKEa/aagl-gtk-on-nix";
      inputs.nixpkgs.follows = "nixpkgs";
      # aagl still pins a rust-overlay that uses the deprecated stdenv.is*
      # aliases (nixpkgs deprecation 2026-05-09); force our newer pin so
      # evaluation stays warning-free.
      inputs.rust-overlay.follows = "rust-overlay";
    };

    # rust toolchain overlay; also injected into aagl (see above).
    rust-overlay.url = "github:oxalica/rust-overlay";

    # linuxqq-wayland-fix - LD_PRELOAD fixes for native-Wayland QQ:
    # in-app screenshot (wlr-screencopy), screen share (PipeWire +
    # portal ScreenCast) and clipboard (Wayland data-control). Tested
    # upstream on niri. Wired up in modules/nixos/desktop/qq-wayland-fix.nix.
    # Intentionally NOT following our nixpkgs: its own pin is irrelevant
    # (the module callPackages from our pkgs), and keeping it lets
    # update-versions.sh read the rev the fix currently tests against.
    # Pinned to v0.2.29 (commit); bump via scripts/update-versions.sh --only=qq.
    # Pin the commit, not the tag ref: annotated tag object hashes are
    # invisible to raw.githubusercontent.com.
    linuxqq-wayland-fix.url = "github:SHORiN-KiWATA/linuxqq-wayland-fix/c54e30d6041d468163eaca075421dd3aea7899db";

    # qq pinned to the nixpkgs rev that linuxqq-wayland-fix tests against
    # (the nixpkgs rev in its own flake.lock), so the injected fixes never
    # run against an unadapted QQ build. Bump together with the fix via
    # scripts/update-versions.sh --only=qq — not by hand.
    nixpkgs-qq.url = "github:NixOS/nixpkgs/c59305bab2065cfecc4944690d9eedbb56f3a9fa";

    # nixos-wsl - run NixOS as a WSL2 distribution. The `wsl` class
    # imports its default module; the `wsl` host additionally exposes
    # `config.system.build.tarballBuilder` for producing a `.wsl` image
    # importable via `wsl --install --from-file`.
    nixos-wsl = {
      url = "github:nix-community/NixOS-WSL/main";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = inputs: import ./outputs inputs;
}
