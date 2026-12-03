# Headless development box: Intel NUC8i5BEHS (i5-8260U, 16 GB).
#
# Disk layout lives in disk-config.nix (disko); this file only owns the
# firmware-facing settings. Everything else comes from the shared base
# modules, so do not restate users, SSH, networking or i18n here.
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
}
