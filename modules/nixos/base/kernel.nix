{ lib, pkgs, ... }:

{
  # Track mainline instead of LTS. Initially motivated by the July 2026
  # briefcase hard-hangs (later diagnosed as a C-state PCIe link-drop on
  # the H410 board — see docs/hard-hang-cstate.md), but still worthwhile
  # for newer nvme / iommu code paths with the KIOXIA EXCERIA.
  boot.kernelPackages = lib.mkDefault pkgs.linuxPackages_latest;
}
