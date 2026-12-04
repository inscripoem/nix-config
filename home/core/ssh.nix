{ ... }:

{
  programs.ssh = {
    enable = true;

    # Opt out of home-manager's legacy "set every common ssh_config knob
    # to its OpenSSH default value" behaviour. That block is on its way
    # to deprecation (release-notes; eval emits a warning otherwise) and
    # every value it would set matches what `ssh` already does without
    # being told, so dropping it changes nothing functionally and just
    # quiets the warning. If we ever want non-default behaviour for one
    # of those knobs (controlMaster, serverAliveInterval, ...), add it
    # explicitly to a settings block below.
    enableDefaultConfig = false;

    settings = {
      # Agent selection is host-specific and deliberately not pinned here:
      # desktop hosts use the 1Password socket from
      # home/desktop/1password.nix, while picobox points at its local
      # home-manager ssh-agent in home/hosts/picobox.nix. Keeping it out of
      # this shared file avoids one host's socket shadowing another's agent.
      # See docs/ssh-agent.md §2 / §10.

      # github.com over port 443: the SSH-over-HTTPS endpoint, used to
      # tunnel out of networks that drop outbound 22.
      "github.com" = {
        HostName = "ssh.github.com";
        Port = 443;
        User = "git";
      };
    };
  };
}
