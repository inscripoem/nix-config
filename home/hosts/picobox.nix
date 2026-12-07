# Headless entry point: core plus the TUI group only. No desktop group, so
# plasma-manager, niri, browser and editor-GUI modules stay out of the closure.
{ ... }:

{
  imports = [ ../tui.nix ];

  # 24/7 SSH identity from sops. The NixOS side is enabled as
  # modules.capabilities.ssh-identity in outputs/default.nix.
  packs.ssh-identity = {
    enable = true;
    provider = "sops";
  };

  # Headless Secret Service for Orca's Antigravity account vault. The
  # matching NixOS capability declares secrets/keyring/picobox.yaml; this pack runs
  # the user service that unlocks it at boot.
  packs.headless-keyring.enable = true;

  packs.toolchain.enable = true;
  home.sessionVariables.CARGO_BUILD_JOBS = "2";

  # OneDrive sync (abraunegg client, monitor-mode user service). The
  # headless box authorises through the device-code flow once; linger is
  # already on, so the user service starts from boot without a login.
  packs.onedrive.enable = true;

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

    dsh = {
      # Frozen TUI preset: bin/dsh and bin/dsh-tui, so Orca serve detects
      # the dsh agent. No desktop.enable — the Electron app is useless
      # headless and the closure stays lean.
      tui.enable = true;
      # Web UI for tailnet clients. The web binds loopback because
      # dsh-pocket dials 127.0.0.1 unconditionally; web.bind = "tailscale"
      # adds dsh-web-forward, which binds the tailscale0 IPv4 resolved at
      # start and forwards to loopback. The firewall opens 3080 on
      # tailscale0 in hosts/picobox/default.nix.
      web.enable = true;
      web.bind = "tailscale";
    };
  };
}
