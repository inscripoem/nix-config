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
          # hermes-kms virtual display: per-client resolution via the
          # out-of-tree DRM/KMS module. Currently OFF: the compositor side
          # works (niri-hermes-fallback.patch degrades the card to
          # display-only, output creation and scanout verified), but both
          # hermes-kms capture paths die on the re-exported linear scanout
          # buffer (radeonsi EGL import EGL_BAD_ALLOC; CPU-copy mmap EPERM)
          # — sessions requesting a virtual display fail 503 instead of
          # falling back. See docs/remote-desktop.md section 3. Re-enable
          # once hermes-kms fixes the imported-object export/mmap handling.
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
          # /games volume is omitted while its disk is physically removed
          # for the hard-freeze experiment (docs/hard-hang-cstate.md);
          # add "/games" back when the disk returns.
          fileSystems = [ "/" ];
        };
        # NCT6798 fan duty + ENE 6K7750 ARGB (Maxsun B760M D4 hardware).
        modules.capabilities.fan-argb.enable = true;
        # T3 Code's `t3 service install` writes a systemd *user* unit
        # (t3code.service); linger starts the user manager at boot and keeps
        # it past logout, so the server answers phone/Tailscale clients
        # without a desktop login. Declarative equivalent of
        # `loginctl enable-linger` (see home/packs/ai/t3code.nix).
        users.users.${vars.username}.linger = true;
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
  ) nixosHosts;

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
