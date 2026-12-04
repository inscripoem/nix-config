# System-side SOPS-hosted SSH identity for headless hosts.
#
# The matching user-side profile is `packs.ssh-identity` with
# provider = "sops" in home/packs/ssh-identity.nix. The secret name and
# path are fixed so the two modules agree: ssh_identity at
# /run/secrets/ssh_identity.
{ config, lib, vars, ... }:
let
  cfg = config.modules.capabilities.ssh-identity;
in {
  options.modules.capabilities.ssh-identity.enable =
    lib.mkEnableOption "SOPS-hosted SSH identity";

  config = lib.mkIf cfg.enable {
    sops.secrets.ssh_identity = {
      sopsFile = ../../../secrets/ssh-identity.yaml;
      owner = vars.username;
      mode = "0400";
    };
  };
}
