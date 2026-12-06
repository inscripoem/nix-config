{ config, inputs, lib, pkgs, vars, ... }:

let
  user = config.users.users.${vars.username};
  # The recipe comes from Flying Circus; `nix flake update` refreshes its input.
  userscan = pkgs.callPackage "${inputs.fc-userscan-src}/pkgs/fc/userscan.nix" { };
  scanUserTools = pkgs.writeShellScript "scan-user-tool-references" ''
    set -eu
    cache_dir="$HOME/.cache/nix-user-tools-scan"
    home_dir="$(${pkgs.coreutils}/bin/realpath -e "$HOME")"
    ${pkgs.coreutils}/bin/mkdir -p "$cache_dir"

    for name in cargo local uv bun-bin bun-tools; do
      case "$name" in
        cargo) target="$HOME/.cargo/bin" ;;
        local) target="$HOME/.local/bin" ;;
        uv) target="$HOME/.local/share/uv/tools" ;;
        bun-bin) target="$HOME/.bun/bin" ;;
        bun-tools) target="$HOME/.bun/install/global" ;;
      esac

      if [ -d "$target" ]; then
        real_target="$(${pkgs.coreutils}/bin/realpath -e "$target")"
        case "$real_target/" in
          "$home_dir/"*) ;;
          *) echo "Refusing to scan a tool directory outside $HOME: $target" >&2; exit 1 ;;
        esac
        echo "Scanning $target"
        # Upstream 0.4.9 does not register roots by default despite its manual.
        ${userscan}/bin/fc-userscan --register --cache "$cache_dir/$name.cache" --quickcheck 0 \
          --exclude '*[sS][eE][cC][rR][eE][tT]*' \
          --exclude '*[tT][oO][kK][eE][nN]*' \
          --exclude '*[aA][uU][tT][hH]*' \
          --exclude '*[kK][eE][yY]*' \
          --exclude '*[pP][aA][sS][sS][wW][oO][rR][dD]*' \
          --exclude 'id_*' --exclude '.env*' \
          --exclude '*.[pP][eE][mM]' --exclude '*.[pP]12' \
          --exclude '.ssh' --exclude '.aws' --exclude '.gnupg' \
          "$target"
      fi
    done
  '';
in

{
  programs.nh = {
    enable = true;
    clean.enable = lib.mkDefault true;
    clean.extraArgs = "--keep-since 4d --keep 3";
    flake = "/home/${vars.username}/nix-config";
  };

  systemd.tmpfiles.rules = lib.mkIf config.programs.nh.clean.enable [
    "d /nix/var/nix/gcroots/per-user/${vars.username} 0700 ${vars.username} ${user.group} -"
  ];

  systemd.services = lib.mkIf config.programs.nh.clean.enable {
    nh-clean = {
      requires = [ "userscan-tools.service" ];
      after = [ "userscan-tools.service" ];
    };

    userscan-tools = {
      description = "Protect user-installed tools from Nix garbage collection";
      environment.HOME = user.home;
      unitConfig.RequiresMountsFor = [ user.home ];
      serviceConfig = {
        Type = "oneshot";
        User = vars.username;
        Group = user.group;
        ExecStart = scanUserTools;
        Nice = 15;
        IOSchedulingClass = "idle";
        CPUQuota = "50%";
      };
    };
  };
}
