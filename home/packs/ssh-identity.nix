# SSH identity and persistent agent profile.
#
# Desktop hosts select provider = "onepassword": the desktop app owns
# SSH_AUTH_SOCK and IdentityAgent, and home/core/git.nix keeps using
# op-ssh-sign.
#
# Headless hosts select provider = "sops": sops-nix writes the identity
# to /run/secrets/ssh_identity, a home-manager ssh-agent loads it at
# login, and Git signs through ssh-keygen against that agent. Enable the
# matching modules.capabilities.ssh-identity on the NixOS side.
{ config, lib, osConfig, pkgs, ... }:

let
  cfg = config.packs.ssh-identity;
in
{
  options.packs.ssh-identity = {
    enable = lib.mkEnableOption "SSH identity and persistent agent profile";

    provider = lib.mkOption {
      type = lib.types.enum [ "onepassword" "sops" ];
      default = "onepassword";
      description = ''
        Where the SSH identity comes from. `onepassword` uses the desktop
        app's agent and `op-ssh-sign`; `sops` loads the identity from
        /run/secrets/ssh_identity into a persistent home-manager agent and
        signs with ssh-keygen.
      '';
    };
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion =
            !cfg.enable
            || cfg.provider != "sops"
            || (osConfig ? sops.secrets.ssh_identity);
          message = ''
            packs.ssh-identity provider = "sops" requires
            modules.capabilities.ssh-identity.enable = true on the NixOS side,
            which declares sops.secrets.ssh_identity.
          '';
        }
        {
          assertion =
            !cfg.enable
            || cfg.provider != "onepassword"
            || (config.xdg.configFile ? "1Password/ssh/agent.toml");
          message = ''
            packs.ssh-identity provider = "onepassword" requires the
            1Password desktop integration from home/desktop/1password.nix.
            Import the desktop group on this host, or use provider = "sops"
            on a headless host.
          '';
        }
      ];
    }

    (lib.mkIf cfg.enable (lib.mkMerge [
      (lib.mkIf (cfg.provider == "onepassword") {
        home.sessionVariables.SSH_AUTH_SOCK = "$HOME/.1password/agent.sock";

        # IdentityAgent takes precedence over $SSH_AUTH_SOCK, so pin it only
        # outside an SSH session; an inbound forwarded socket stays usable.
        programs.ssh.settings."Match host * exec \"test -z $SSH_TTY\"" = {
          IdentityAgent = "~/.1password/agent.sock";
        };
      })

      (lib.mkIf (cfg.provider == "sops") {
        services.ssh-agent.enable = true;

        systemd.user.services.ssh-agent-load = {
          Unit = {
            Description = "Load the SSH identity from sops into ssh-agent";
            After = [ "ssh-agent.service" ];
            Requires = [ "ssh-agent.service" ];
          };
          Service = {
            Type = "oneshot";
            # sops-nix writes the secret at activation; under linger the
            # user manager can start earlier, so wait briefly for the file.
            ExecStartPre = pkgs.writeShellScript "wait-for-ssh-identity" ''
              i=0
              while [ "$i" -lt 60 ]; do
                if [ -r /run/secrets/ssh_identity ]; then
                  exit 0
                fi
                ${pkgs.coreutils}/bin/sleep 1
                i=$((i + 1))
              done
              exit 1
            '';
            ExecStart = "${pkgs.openssh}/bin/ssh-add /run/secrets/ssh_identity";
            Environment = [ "SSH_AUTH_SOCK=%t/ssh-agent" ];
          };
          Install.WantedBy = [ "default.target" ];
        };

        # OpenSSH reads the agent from the environment. ssh-keygen does not
        # read ssh_config, so the signing wrapper supplies the same fallback.
        programs.ssh.settings."*".IdentityAgent = "SSH_AUTH_SOCK";
        programs.git.settings.gpg.ssh.program =
          toString (pkgs.writeShellScript "ssh-keygen-agent" ''
            export SSH_AUTH_SOCK="''${SSH_AUTH_SOCK:-''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/ssh-agent}"
            exec ${pkgs.openssh}/bin/ssh-keygen "$@"
          '');
      })
    ]))
  ];
}