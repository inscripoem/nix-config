{ config, lib, pkgs, ... }:
let cfg = config.modules.capabilities.smart;
in {
  options.modules.capabilities.smart.enable =
    lib.mkEnableOption "disk health surveillance (smartmontools, nvme-cli)";
  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      pkgs.smartmontools
      pkgs.nvme-cli
    ];
    services.smartd = {
      enable = true;
      autodetect = true;
      # The scheduled self-tests (-s: short daily 02:xx, long Sat 03:xx) are
      # paused for the hard-freeze attribution: four overnight freezes landed
      # inside the test window, and the 2026-11-24 02:26 one died mid-test
      # (docs/hard-hang-cstate.md). Attribute polling, temperature warnings
      # and notifications stay on. Restore by re-adding
      # "-s (S/../.././02|L/../../6/03)" to the line below.
      defaults.autodetected = "-a -o on -S on -n standby,q -W 4,60,75";
      notifications.wall.enable = true;
    };
  };
}
