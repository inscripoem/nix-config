# Headless development box: Intel NUC8i5BEHS (i5-8260U, 16 GB).
#
# Disk layout lives in disk-config.nix (disko). This file owns the
# firmware-facing settings and the host-local network policy; everything
# else comes from the shared base modules, so do not restate users, SSH,
# networking or i18n here.
{ vars, ... }:

{
  imports = [
    ./hardware-configuration.nix
    ./disk-config.nix
  ];

  # The persistent ssh-agent consumes this identity. Only picobox is a
  # recipient of the file (see .sops.yaml); sops-nix decrypts it at
  # activation for the login user that runs the agent.
  sops.secrets.ssh_identity = {
    sopsFile = ../../secrets/ssh-identity.yaml;
    owner = vars.username;
    mode = "0400";
  };

  networking.hostName = "picobox";

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  hardware.enableRedistributableFirmware = true;

  # Reachability is decided by the firewall, not the bind address: every
  # service here listens on all interfaces so a tailscale restart cannot
  # leave it unreachable, and these rules are the only thing that lets
  # traffic in.
  #
  # Tailnet only:
  #   3426  magpie management page (the gateway itself stays on
  #         127.0.0.1:3425 and is reached through the page's proxy)
  #   6768  orca serve, web client and CLI
  networking.firewall.interfaces."tailscale0".allowedTCPPorts = [
    3426
    6768
  ];

  # Local network: the magpie gateway only, so a machine on the same switch
  # can point ANTHROPIC_BASE_URL / OPENAI_BASE_URL at this box without a
  # tailnet hop. An open port is not an open door — callers still need a key
  # issued by `magpie gateway-key`.
  networking.firewall.allowedTCPPorts = [ 3425 ];
}
