# Focus the Hermes-KMS virtual output when a client connects.
#
# The output can already be present: Hermes keeps a paused session's output
# until its re-exec or a service restart, so an absent->present trigger is
# unreliable. Follow the user service journal instead; every new client logs
# "CLIENT CONNECTED", which covers both a fresh session and a resumed one.
# The output can appear just after that line, so poll briefly and only focus
# once it has a current mode (a connected-but-disabled head has none).
{ pkgs, config, lib, ... }:

let
  cfg = config.programs.niri;
  isLinux = pkgs.stdenv.hostPlatform.isLinux;

  focusVirtualOutput = pkgs.writeShellApplication {
    name = "niri-focus-virtual-output";
    runtimeInputs = [ cfg.package pkgs.jq ] ++ lib.optionals isLinux [ pkgs.systemd ];
    text = ''
      set -euo pipefail

      journalctl --user -u hermes.service -f -n 0 -o cat | while IFS= read -r line; do
        case "$line" in
          *"CLIENT CONNECTED"*) ;;
          *) continue ;;
        esac

        for _ in 1 2 3 4 5 6 7 8 9 10; do
          if niri msg --json outputs | jq -e 'to_entries[] | select(.key == "Virtual-1") | .value.current_mode != null' >/dev/null 2>&1; then
            niri msg action focus-monitor Virtual-1 || true
            break
          fi
          sleep 0.2
        done
      done
    '';
  };
in
{
  config = lib.mkIf isLinux {
    systemd.user.services.niri-focus-virtual-output = {
      Unit = {
        Description = "Focus the Hermes virtual output on client connect";
        After = [ "niri.service" ];
        PartOf = [ "niri.service" ];
      };
      Service = {
        ExecStart = "${focusVirtualOutput}/bin/niri-focus-virtual-output";
        Restart = "always";
        RestartSec = "1s";
      };
      Install.WantedBy = [ "niri.service" ];
    };
  };
}