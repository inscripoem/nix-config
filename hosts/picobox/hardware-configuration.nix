# picobox hardware facts, written by hand rather than by nixos-generate-config.
#
# There is deliberately no `fileSystems` block here: disko owns that in
# disk-config.nix, and declaring the same mount points in two places would
# produce conflicting module definitions. On the running system this file
# should be regenerated with `nixos-generate-config --show-hardware-config`
# before it is committed anywhere.
{ config, lib, modulesPath, ... }:

{
  imports = [ (modulesPath + "/installer/scan/not-detected.nix") ];

  # `e1000e` is load-bearing: nixos-anywhere kexecs into the installer, and
  # stage-1 must bring up the I219-V from inside the initrd. Without it the
  # installer boots with no network and is unreachable.
  boot.initrd.availableKernelModules = [
    "e1000e"
    "nvme"
    "xhci_pci"
    "ahci"
    "usbhid"
    "usb_storage"
    "sd_mod"
  ];
  boot.initrd.kernelModules = [ "e1000e" ];
  boot.kernelModules = [ "kvm-intel" ];
  boot.extraModulePackages = [ ];

  hardware.cpu.intel.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;
}
