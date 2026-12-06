{ self, nixpkgs, plasma-manager, disko, zen-browser, artcraft, niri, ... }@inputs:
let
  vars = import ../vars;

  # Desktop-oriented HM shared modules (plasma-manager, zen-browser,
  # artcraft apps).
  desktopHmModules = [
    plasma-manager.homeModules.plasma-manager
    zen-browser.homeModules.beta
    artcraft.homeManagerModules.default
  ];

  # niri-flake still requires libdisplay-info 0.2, which was removed from
  # nixpkgs unstable on 2026-08-04. Reuse the exact 0.2.0 package from
  # niri-flake's own stable nixpkgs input until upstream supports 0.3.
  niriCompatOverlay = _final: prev: {
    libdisplay-info_0_2 =
      niri.inputs.nixpkgs-stable.legacyPackages.${prev.stdenv.hostPlatform.system}.libdisplay-info_0_2;
  };
  # Patched niri-unstable (the compositor the niri module runs): a
  # secondary DRM device whose per-device renderer cannot support any plane
  # format (virtual display drivers exposing DRIVER_RENDER for their own
  # UAPI, e.g. Hermes-KMS) falls back to display-only instead of dropping
  # the connector. See pkgs/niri-hermes-fallback.patch.
  niriHermesFallbackOverlay = final: prev: {
    niri-unstable = prev.niri-unstable.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [ ../pkgs/niri-hermes-fallback.patch ];
    });
  };
  niriOverlays = [
    niriCompatOverlay
    niri.overlays.niri
    niriHermesFallbackOverlay
  ];

  # Host declaration table — class/capability model.
  nixosHosts = {
    briefcase = {
      arch = "x86_64-linux";
      hardwarePath = ../hosts/briefcase;
      classes = [ "desktop" "lan" ];
      hmEntryPoint = ../home/hosts/briefcase.nix;
      hmSharedModules = desktopHmModules;
      deploy = false;
      extraModules = [
        disko.nixosModules.disko
        niri.nixosModules.niri
        { nixpkgs.overlays = niriOverlays; }
      ];
      extraConfig = {
        modules.capabilities.gaming = {
          enable = true;
          # AAGL launchers must be enabled explicitly (they each pull a
          # large wine closure). Currently: Genshin + HSR only.
          aagl.anime-game-launcher.enable = true;
          aagl.honkers-railway-launcher.enable = true;
          # aagl.sleepy-launcher.enable = true;  # Zenless Zone Zero
        };
        modules.capabilities.hermes = {
          enable = true;
          # prelogin: disabled 2026-11-29. With it on, the greetd greeter
          # and the user session hand off DRM master while the hermes-kms
          # virtual display is active, and two consecutive logins ended in
          # a black screen (greeter fine; the user niri never took the
          # output). The dual-service handoff below is the pre-A380
          # behaviour and costs a 5-8 s stream drop at login. Rollback:
          # prelogin = true together with virtualDisplay.enable = true.
          prelogin = false;
          # hermes-kms virtual display: disabled 2026-11-29. It is an
          # out-of-tree DRM/KMS module (experimental upstream) and the only
          # kernel-level component added in the A380 era; it also takes
          # part in the login handoff above. The stream now follows the
          # physical output (DP-3) instead of a per-client virtual one.
          # Re-enable with prelogin = true for the zero-copy virtual path.
          virtualDisplay.enable = false;
          # Dux Greeter runs niri as dms-greeter. Use that session's direct
          # wlr-screencopy socket because root KMS capture hits
          # EGL_BAD_MATCH while importing the root capture frame on this host.
          greeterWaylandUser = "dms-greeter";
        };
        modules.capabilities."1password".enable = true;
        modules.capabilities.smart.enable = true;
        modules.capabilities.deploy-tools.enable = true;
        modules.capabilities.remote-builder.enable = true;
        modules.capabilities.nixbuild-net.enable = true;
        modules.capabilities.tailscale.enable = true;
        modules.capabilities.wifi-profiles.enable = true;
        modules.capabilities.docker.enable = true;
        modules.capabilities.lan-mouse.enable = true;
        modules.capabilities.bluetooth.enable = true;
        modules.capabilities.oom-guard.enable = true;
        modules.capabilities.btrfs-scrub = {
          enable = true;
          # "/" covers the root filesystem's subvolumes. The separate
          # /games volume is omitted while its disk holds the temporary
          # Debian freeze-control install; add "/games" back to scrub when
          # the disk returns to /games after the freeze is fixed.
          fileSystems = [ "/" ];
        };
        # Freeze-experiment night-class cut (2026-11-27, one variable class
        # per night; see docs/hard-hang-cstate.md + briefcase-watchdog
        # PLAN.md). REVERT once the freeze culprit is named:
        # - nh-clean: nightly midnight store GC; two deaths (11-25 00:30,
        #   11-27 00:51) sit inside its window. Store grows unchecked while
        #   disabled — revert promptly.
        # - smartd: full stop. The -s pause (11-24) kept the 30-min
        #   attribute/temperature polling alive via NVMe admin passthrough
        #   — the same command path as the 4/4 night-death self-tests.
        # - btrfs autoScrub: same NVMe stress class (308 GiB in ~3 min).
        # The hermes-watchdog timer is no longer cut: restored 2026-11-28 so
        # the prelogin host recovers a still-alive TLS wedge on its own; its
        # 2-min device-teardown churn is accepted back into the experiment.
        programs.nh.clean.enable = nixpkgs.lib.mkForce false;
        services.smartd.enable = nixpkgs.lib.mkForce false;
        services.btrfs.autoScrub.enable = nixpkgs.lib.mkForce false;
        # NCT6798 fan duty + ENE 6K7750 ARGB (Maxsun B760M D4 hardware).
        modules.capabilities.fan-argb.enable = true;
        # Linger: greetd auto-login is off (2026-11-25, keyring-safe PAM
        # login), so without this the user manager — hermes stream host,
        # hermes-gateway, the cityu AI tunnel/guard, dsh-web — stays down
        # from boot until someone logs in, killing headless remote access.
        users.users.${vars.username}.linger = true;
      };
    };

    # Headless development box (Intel NUC8i5BEHS). The `server` class gives it
    # the stable kernel and kernel.panic=60, so an unattended hang reboots
    # instead of sitting dark until someone walks over to it.
    picobox = {
      arch = "x86_64-linux";
      hardwarePath = ../hosts/picobox;
      classes = [ "server" "lan" ];
      hmEntryPoint = ../home/hosts/picobox.nix;
      hmSharedModules = [ ];
      deploy = false;
      extraModules = [ disko.nixosModules.disko ];
      extraConfig = {
        modules.capabilities.smart.enable = true;
        modules.capabilities.btrfs-scrub = {
          enable = true;
          # "/" is the NVMe root; "/data" is the standalone 860 EVO btrfs.
          fileSystems = [ "/" "/data" ];
        };
        modules.capabilities.docker.enable = true;
        # Opt-in per host by design: a server must never kill processes
        # silently unless its own host declaration asked for it.
        modules.capabilities.oom-guard.enable = true;
        # Remote access path for the agent runtimes. tailscale is the only
        # capability that reaches the network beyond the LAN; the ports it
        # exposes are host-local policy and live in hosts/picobox/default.nix.
        modules.capabilities.tailscale.enable = true;
        # SOPS-hosted SSH identity for the persistent home-manager agent
        # (packs.ssh-identity provider = "sops" in home/hosts/picobox.nix).
        modules.capabilities.ssh-identity.enable = true;
        # Remote builds and the WiFi backup path. Both files have dedicated
        # SOPS rules that include picobox; see .sops.yaml.
        modules.capabilities.nixbuild-net.enable = true;
        modules.capabilities.wifi-profiles.enable = true;
        # Headless Secret Service for Orca's Antigravity account vault.
        # The matching user service is packs.headless-keyring in the HM entry.
        modules.capabilities.headless-keyring.enable = true;
      };
    };

    vm = {
      arch = "x86_64-linux";
      hardwarePath = ../hosts/vm;
      classes = [ "vm" "desktop" "lan" ];
      hmEntryPoint = ../home/hosts/vm.nix;
      hmSharedModules = desktopHmModules;
      deploy = false;
      extraModules = [
        niri.nixosModules.niri
        { nixpkgs.overlays = niriOverlays; }
      ];
      extraConfig = {
        modules.capabilities.tailscale.enable = true;
      };
    };

    nutshell = {
      arch = "x86_64-linux";
      hardwarePath = ../hosts/nutshell;
      classes = [ "wsl" ];
      hmEntryPoint = ../home/hosts/nutshell.nix;
      hmSharedModules = [ ];
      deploy = false;
      extraModules = [ ];
      extraConfig = { };
    };
  };

  mkNixos = import ../lib/mkNixos.nix {
    inherit inputs vars nixpkgs;
  };

  nixosConfigurations = nixpkgs.lib.mapAttrs (name: spec:
    mkNixos (spec // { inherit name; })
  ) nixosHosts // {
    # Temporary live-debug ISO for the hard-freeze control experiment
    # (docs/hard-hang-cstate.md, freeze series 2026-11): a pristine installer
    # environment carrying ONLY the freeze-debug kernel params (netconsole to
    # the ESP32 watchdog + loglevel=7) and the same latest kernel series as
    # briefcase, so the kernel-version axis stays identical. Booted overnight
    # as a control against the configured system:
    #   * live env freezes too -> configuration and install layers are
    #     excluded; suspicion moves to firmware/hardware.
    #   * live env survives -> the configuration layer becomes the prime
    #     suspect; bisect by nights (suspend services, toggle kernelParams
    #     one at a time).
    # The ESP32 watchdog stays quiet all night (no heartbeat service on
    # live -> the "ping alive, heartbeat lost" notify branch), then pushes
    # recovery-exhausted alerts to ntfy if the live env freezes.
    # Build: nix build .#nixosConfigurations.live-debug.config.system.build.isoImage
    # NOTE: remove this entry once the freeze root cause is found.
    live-debug = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        "${nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix"
        ({ lib, pkgs, ... }: {
          # Same kernel series as briefcase (linuxPackages_latest of this
          # pinned nixpkgs).
          boot.kernelPackages = lib.mkForce pkgs.linuxPackages_latest;
          # The installer cd enables zfs support by default; zfs for kernel
          # 7.3 is marked broken in this nixpkgs snapshot and the live env
          # has no use for it.
          boot.supportedFilesystems.zfs = lib.mkForce false;
          boot.kernelModules = [ "netconsole" ];
          boot.kernelParams = [
            # src-ip empty: binds to whatever address enp5s0 gets from DHCP.
            "netconsole=@/enp5s0,6666@192.168.0.90/"
            "loglevel=7"
          ];
          # Morning forensics over SSH (board netlog/events are also on HTTP
          # at 192.168.0.90).
          services.openssh.enable = true;
          users.users.root.openssh.authorizedKeys.keys =
            [ (builtins.readFile ../keys/ssh-ed25519.pub) ];
        })
      ];
    };
  };

  # macOS hosts use only fields consumed by the Darwin assembler. Deployment
  # stays local (darwin-rebuild); colmena/deploy-rs are NixOS-only.
  mkDarwin = import ../lib/mkDarwin.nix {
    inherit inputs vars;
  };

  darwinHosts = {
    air = {
      arch = "aarch64-darwin";
      hostModule = ../hosts/air;
      hmEntryPoint = ../home/hosts/air.nix;
    };
  };

  darwinConfigurations = nixpkgs.lib.mapAttrs (name: spec:
    mkDarwin (spec // { inherit name; })
  ) darwinHosts;
in
{
  inherit nixosHosts nixosConfigurations darwinHosts darwinConfigurations;

  # Registration-completeness and class-usage audit (consumed by
  # `just lint-modules`; see lib/check-registration.nix).
  moduleRegistration = import ../lib/check-registration.nix {
    lib = nixpkgs.lib;
    src = self;
    inherit inputs;
  };

  colmena = import ./colmena.nix (inputs // { inherit nixosHosts vars; });
  deploy = import ./deploy.nix (inputs // { inherit nixosHosts; });

  # Colmena 0.5 requires this output for direct flake evaluation.
  colmenaHive = inputs.colmena.lib.makeHive self.outputs.colmena;
}
