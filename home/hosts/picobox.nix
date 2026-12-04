# Headless entry point: core plus the TUI group only. No desktop group, so
# plasma-manager, niri, browser and editor-GUI modules stay out of the closure.
{ pkgs, ... }:

{
  imports = [ ../tui.nix ];

  # 24/7 SSH identity. sops-nix decrypts /run/secrets/ssh_identity at
  # activation; this user service loads it into a persistent agent. The
  # key is the personal Ed25519 identity (keys/ssh-ed25519.pub).
  services.ssh-agent.enable = true;

  systemd.user.services.ssh-agent-load = {
    Unit = {
      Description = "Load the picobox SSH identity into ssh-agent";
      After = [ "ssh-agent.service" ];
      Requires = [ "ssh-agent.service" ];
    };
    Service = {
      Type = "oneshot";
      # sops-nix writes the secret at activation; under linger the user
      # manager can start earlier, so wait briefly for the file.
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

  # OpenSSH reads the agent from the environment. ssh-keygen does not read
  # ssh_config, so the signing wrapper supplies the same socket fallback.
  programs.ssh.settings."*".IdentityAgent = "SSH_AUTH_SOCK";
  programs.git.settings.gpg.ssh.program =
    toString (pkgs.writeShellScript "ssh-keygen-agent" ''
      export SSH_AUTH_SOCK="''${SSH_AUTH_SOCK:-''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/ssh-agent}"
      exec ${pkgs.openssh}/bin/ssh-keygen "$@"
    '');

  packs.toolchain.enable = true;

  # Agent runtime host. The agents themselves are CLIs, so the only thing
  # that needs to survive without a desktop session is the layer above them:
  # magpie speaks one translating endpoint to all of them, and orca serve
  # hosts the sessions that remote clients attach to.
  packs.ai = {
    enable = true;

    # Opt-outs from the `default = cfg.enable` group — none of these earn
    # their place on a box nobody sits in front of:
    aichat.enable = false; # TUI chat card, duplicates the agent CLIs
    ck.enable = false; # semantic search over local code only
    zcode.enable = false; # GUI launcher plus its .desktop entry

    # Kept from that group: claude-code, codex, opencode, antigravity-cli,
    # rtk. Added here:
    hermes-agent.enable = true;
    # Gateway on 127.0.0.1:3425 from the terminal build (no WebKit).
    magpie.headless = true;
    # Runtime server on 0.0.0.0:6768; the firewall opens it on tailscale0
    # only (see outputs/default.nix). Pairing happens at runtime with
    # `orca pair --address <host>`, so no address lives in this file.
    orca.serve.enable = true;
  };
}
