# Headless Secret Service for hosts without a desktop login.
#
# The keyring's unlock password is a SOPS secret consumed by the matching
# Home Manager pack (`packs.headless-keyring`). sops-nix writes it to
# /run/secrets/keyring_pass; the user service feeds it to
# gnome-keyring-daemon --unlock. The keyring file itself stays in
# ~/.local/share/keyrings; this module only supplies the boot-time credential.
#
# One file per host: secrets/keyring/<networking.hostName>.yaml. Sharing a
# password between hosts would let any host decrypt every other host's
# credential and couple their rotations, while the keyrings themselves stay
# host-local anyway. Override `sopsFile` when the file name differs from the
# host name.
{ config, lib, vars, ... }:
let
  cfg = config.modules.capabilities.headless-keyring;
in
{
  options.modules.capabilities.headless-keyring = {
    enable = lib.mkEnableOption "headless GNOME Keyring Secret Service";

    sopsFile = lib.mkOption {
      type = lib.types.path;
      default = ../../../secrets/keyring/${config.networking.hostName}.yaml;
      description = ''
        SOPS file holding keyring_pass for this host. Defaults to the
        per-host convention secrets/keyring/<networking.hostName>.yaml;
        override when the file name and host name differ.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    sops.secrets.keyring_pass = {
      sopsFile = cfg.sopsFile;
      owner = vars.username;
      mode = "0400";
    };
  };
}
