# Headless development box: Intel NUC8i5BEHS (i5-8260U, 16 GB).
#
# Disk layout lives in disk-config.nix (disko). This file owns firmware-facing
# settings and host-local policy; shared base modules provide users, SSH,
# networking defaults and i18n.
{ ... }:

{
  imports = [
    ./hardware-configuration.nix
    ./disk-config.nix
  ];

  networking.hostName = "picobox";

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  hardware.enableRedistributableFirmware = true;

  # Limit default build load on this always-on host.
  nix.settings.max-jobs = 1;
  nix.settings.cores = 2;

  # Reachability is decided by the firewall, not the bind address: every
  # service here listens on all interfaces so a tailscale restart cannot
  # leave it unreachable, and these rules are the only thing that lets
  # traffic in. The one exception is the dsh web pair: the web service
  # binds loopback (dsh-pocket dials 127.0.0.1 unconditionally), and the
  # dsh-web-forward user unit listens on the tailscale0 IPv4 resolved at
  # its start (see packs.ai.dsh.web.bind in home/hosts/picobox.nix), so a
  # tailnet that re-issues a different IP needs `systemctl --user restart
  # dsh-web-forward`.
  #
  # Tailnet only:
  #   3426  magpie management page (the gateway itself stays on
  #         127.0.0.1:3425 and is reached through the page's proxy)
  #   3080  dsh web UI
  #   6768  orca serve, web client and CLI
  networking.firewall.interfaces."tailscale0".allowedTCPPorts = [
    3426
    3080
    6768
  ];

  # Local network: the magpie gateway only, so a machine on the same switch
  # can point ANTHROPIC_BASE_URL / OPENAI_BASE_URL at this box without a
  # tailnet hop. An open port is not an open door — callers still need a key
  # issued by `magpie gateway-key`.
  networking.firewall.allowedTCPPorts = [ 3425 ];
}
