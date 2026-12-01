{
  disko.devices = {
    disk = {
      main = {
        type = "disk";
        device = "/dev/disk/by-id/nvme-KIOXIA-EXCERIA_G2_SSD_84SA10FWKQJP";
        content = {
          type = "gpt";
          partitions = {
            ESP = {
              size = "1G";
              type = "EF00";
              priority = 1;
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                mountOptions = [ "umask=0077" ];
              };
            };
            root = {
              size = "100%";
              content = {
                type = "btrfs";
                extraArgs = [ "-f" ]; 
                
                subvolumes = {
                  "@root" = {
                    mountpoint = "/";
                    mountOptions = [ "compress=zstd" "noatime" ];
                  };
                  "@home" = {
                    mountpoint = "/home";
                    mountOptions = [ "compress=zstd" "noatime" ];
                  };
                  "@nix" = {
                    mountpoint = "/nix";
                    mountOptions = [ "compress=zstd" "noatime" ];
                  };
                  "@swap" = {
                    mountpoint = "/.swapvol";
                    swap = {
                      swapfile.size = "8G";
                    };
                  };
                };
              };
            };
          };
        };
      };

      # Games data volume on the repurposed retired 1TB disk (formatted
      # 2026-11-07 via ~/nix-config-migration/disk-games.nix). Data disk
      # only — no ESP, no boot role. Partlabel: disk-games-root.
      #
      # 2026-12: the disk temporarily holds the Debian freeze-control
      # install, so disk-games-root is absent. The block stays because
      # /games returns after the freeze is fixed. `nofail` plus the short
      # x-systemd.device-timeout avoid the 90 s boot wait for the missing
      # partlabel in the meantime.
      games = {
        type = "disk";
        device = "/dev/disk/by-id/nvme-KIOXIA-EXCERIA_SSD_Y03A617IK2V2";
        content = {
          type = "gpt";
          partitions = {
            root = {
              size = "100%";
              content = {
                type = "btrfs";
                extraArgs = [ "-f" ];
                subvolumes = {
                  "@games" = {
                    mountpoint = "/games";
                    mountOptions = [ "compress=zstd" "noatime" "nofail" "x-systemd.device-timeout=3s" ];
                  };
                };
              };
            };
          };
        };
      };
    };
  };
}
