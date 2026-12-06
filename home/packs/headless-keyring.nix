# Headless Secret Service (org.freedesktop.secrets) for hosts with no
# desktop login. The service unlocks the user's login keyring with the SOPS
# password declared by modules/nixos/capabilities/headless-keyring.nix.
#
# This is a user-session service, not a system one: only processes in the
# user's D-Bus session can use it. Apps on the same session share the
# unlocked collection through libsecret; the password is never distributed
# to them.
{ config, lib, osConfig, pkgs, ... }:
let
  cfg = config.packs.headless-keyring;
in
{
  options.packs.headless-keyring.enable =
    lib.mkEnableOption "headless GNOME Keyring Secret Service";

  config = lib.mkMerge [
    {
      # Refuse to build on a host that already runs the desktop keyring.
      # The desktop group (modules/nixos/desktop/keyring.nix) starts
      # gnome-keyring through PAM; this service's --replace would steal
      # org.freedesktop.secrets from it.
      assertions = [
        {
          assertion = !cfg.enable || !(osConfig.services.gnome.gnome-keyring.enable or false);
          message = ''
            packs.headless-keyring is for hosts without a desktop session.
            This host already enables services.gnome.gnome-keyring (PAM
            unlock); enable only one Secret Service provider.
          '';
        }
        {
          assertion = !cfg.enable || (osConfig ? sops.secrets.keyring_pass);
          message = ''
            packs.headless-keyring requires
            modules.capabilities.headless-keyring.enable on the NixOS side,
            which declares sops.secrets.keyring_pass.
          '';
        }
        {
          assertion = !cfg.enable || pkgs.stdenv.hostPlatform.isLinux;
          message = "packs.headless-keyring uses systemd user units; Linux only.";
        }
      ];
    }

    (lib.mkIf cfg.enable {
      home.packages = [ pkgs.gnome-keyring ];

      systemd.user.services.headless-keyring = {
        Unit = {
          Description = "GNOME Keyring Secret Service (headless)";
          # The daemon owns a name on the user bus; do not start before it.
          After = [ "dbus.socket" ];
          Wants = [ "dbus.socket" ];
          # A missing or malformed SOPS secret should fail visibly, not
          # restart forever. Five attempts cover a slow activation race.
          StartLimitIntervalSec = 300;
          StartLimitBurst = 5;
        };

        Service = {
          # The bus name is the readiness signal; ExecStartPost additionally
          # waits for the login collection to report Locked=false.
          Type = "dbus";
          BusName = "org.freedesktop.secrets";

          ExecStart = "${pkgs.writeShellScript "headless-keyring" ''
            set -eu
            secret=/run/secrets/keyring_pass

            # A lingering user manager can start before sops-nix finishes
            # writing /run/secrets. Wait up to 60 seconds, then fail.
            for _ in {1..600}; do
              if [ -r "$secret" ]; then
                break
              fi
              ${pkgs.coreutils}/bin/sleep 0.1
            done
            if [ ! -r "$secret" ]; then
              echo "headless-keyring: missing $secret" >&2
              exit 1
            fi

            # --unlock reads the login-keyring password from stdin. The SOPS
            # value is a single random base64 line; strip its newline.
            exec ${pkgs.gnome-keyring}/bin/gnome-keyring-daemon \
              --foreground --replace --unlock --components=secrets \
              < <(${pkgs.coreutils}/bin/tr -d '\n' < "$secret")
          ''}";

          ExecStartPost = "${pkgs.writeShellScript "headless-keyring-ready" ''
            for _ in {1..100}; do
              out=$(${pkgs.glib}/bin/gdbus call --session \
                --dest org.freedesktop.secrets \
                --object-path /org/freedesktop/secrets/collection/login \
                --method org.freedesktop.DBus.Properties.Get \
                org.freedesktop.Secret.Collection Locked 2>/dev/null) || true
              case "$out" in
                *false*) exit 0 ;;
              esac
              ${pkgs.coreutils}/bin/sleep 0.2
            done
            echo "headless-keyring: login collection is not unlocked" >&2
            exit 1
          ''}";

          Restart = "on-failure";
          RestartSec = 5;
          # The secret wait can consume most of the default start timeout.
          TimeoutStartSec = 120;
        };

        Install.WantedBy = [ "default.target" ];
      };
    })
  ];
}
