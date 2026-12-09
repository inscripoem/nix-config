final: prev: {
  harmonyos-sans = final.callPackage ./harmonyos-sans.nix { };
  # plasma-wayland-protocols lives under kdePackages in nixpkgs, not top level.
  hermes = final.callPackage ./hermes/default.nix {
    plasma-wayland-protocols = final.kdePackages.plasma-wayland-protocols;
    mcpp = final.mcpp-tool;
  };
  # Out-of-tree kernel module built against linuxPackages_latest (the
  # briefcase kernel per base/kernel.nix). hermes.nix callPackages it again
  # with the host's actual boot kernel packages when virtualDisplay is
  # enabled; this overlay entry exists so the updater can build it.
  hermes-kms = final.callPackage ./hermes-kms {
    kernel = final.linuxPackages_latest.kernel;
    kernelModuleMakeFlags = final.linuxPackages_latest.kernelModuleMakeFlags;
  };
  siyuan = final.callPackage ./siyuan.nix { };
  workbuddy = final.callPackage ./workbuddy.nix { };
  "cc-switch" = final.callPackage ./cc-switch.nix { };
  magpie = final.callPackage ./magpie.nix { };
  notion-electron = final.callPackage ./notion-electron.nix { };
  zcode-cli = final.callPackage ./zcode-cli.nix { };
  # mcpp-community's C++ build tool, distinct from nixpkgs' `mcpp` C
  # preprocessor (which xrdb/souffle/zeroc-ice consume); do not shadow that
  # attribute. Only pkgs/hermes uses this one.
  mcpp-tool = final.callPackage ./mcpp/default.nix { };
  glances = final.callPackage ./glances.nix { originalGlances = prev.glances; };
  ene-fanctl = final.callPackage ./ene-fanctl.nix { };

  # atuin 18.23.0's e2e tests are pty/timing-sensitive and hang in the
  # darwin build sandbox, which is why hydra publishes no darwin binary:
  # - e2e_capture's filtered_commands_leave_no_captured_output times out.
  # - every e2e_pty test of the bash+preexec fixture ("setup_2_tests_shells_
  #   bash_preexec_toml") hangs on "waiting for shell session ID" while the
  #   blesh/fish/zsh fixtures pass. --skip matches substrings, so one entry
  #   drops the whole fixture. Extend nixpkgs' own sandbox-incompatible
  #   checkFlags skip list, darwin-only so Linux hosts keep their hydra hits.
  atuin =
    if prev.stdenv.hostPlatform.isDarwin then
      prev.atuin.overrideAttrs (old: {
        checkFlags = (old.checkFlags or [ ]) ++ [
          "--skip=filtered_commands_leave_no_captured_output"
          "--skip=setup_2_tests_shells_bash_preexec_toml"
        ];
      })
    else
      prev.atuin;

  # nixpkgs marks gtk2 broken as part of its removal, but Lutris 0.5.22
  # still lists it in the FHS multiPkgs for legacy games. Rebuild the same
  # FHS arguments without that single dependency instead of globally
  # unbreaking gtk2. Remove this override once Lutris drops gtk2.
  lutris =
    let
      args = prev.lutris.passthru.args;
      withoutGtk2 = packageSet:
        builtins.filter (p: (p.pname or "") != "gtk+") (args.multiPkgs packageSet);
    in
    prev.buildFHSEnv (args // { multiPkgs = withoutGtk2; });

  ww-manager = final.callPackage ./ww-manager.nix { };
}
