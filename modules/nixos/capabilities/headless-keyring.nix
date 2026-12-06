# Headless Secret Service for hosts without a desktop login.
#
# The keyring's unlock password is a SOPS secret consumed by the matching
# Home Manager pack (`packs.headless-keyring`). sops-nix writes it to
# /run/secrets/keyring_pass; the user service feeds it to
# gnome-keyring-daemon --unlock. The keyring file itself stays in
# ~/.local/share/keyrings; this module only supplies the boot-time credential.
{ config, lib, vars, ... }:
let
  cfg = config.modules.capabilities.headless-keyring;
in
{
  options.modules.capabilities.headless-keyring.enable =
    lib.mkEnableOption "headless GNOME Keyring Secret Service";

  config = lib.mkIf cfg.enable {
    sops.secrets.keyring_pass = {
      sopsFile = ../../../secrets/keyring.yaml;
      owner = vars.username;
      mode = "0400";
    };
  };
}
