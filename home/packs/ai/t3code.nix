# T3 Code (t3.codes) — control surface for coding agents, from the
# llm-agents input's source build. Two binaries land in the profile:
# `t3` (the server that the desktop app, browser and mobile clients talk
# to) and `t3code-desktop` (the Electron GUI; niri's session-wide
# NIXOS_OZONE_WL=1 makes it a native Wayland client). Version bumps ride
# llm-agents flake updates — no update-versions.sh section.
#
# Runtime notes (upstream docs/user/background-service.md):
# - Persistence: `t3 service install` creates the systemd *user* unit
#   t3code.service. It needs linger to start at boot and survive logout —
#   pre-armed declaratively in briefcase's extraConfig
#   (users.users.<name>.linger). After an llm-agents bump + GC the
#   installed unit still execs a collected store path; re-run
#   `t3 service install` to repair (upstream's own repair path).
# - Do NOT run `t3 update` / `t3 uninstall` here: the former downloads
#   upstream releases into ~/.t3 and switches behind the flake's back,
#   the latter tries to remove a read-only store launcher. Versions move
#   only via flake updates.
# - No system tray upstream: closing the window exits the GUI; the
#   server (service) is the resident part.
{ config, lib, pkgs, llm-agents, ... }:

let
  cfg = config.packs.ai;
  agentPkgs = llm-agents.packages.${pkgs.stdenv.hostPlatform.system};
in
{
  options.packs.ai.t3code = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = cfg.enable;
      description = "T3 Code agent control surface (t3 server + t3code-desktop GUI)";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.t3code.enable {
      home.packages = [
        # `t3` CLI + desktop output. The wrapper prefixes PATH with the
        # provider CLIs T3 controls (codex, claude-code, cursor-agent,
        # grok, opencode) — they join the closure by upstream design.
        agentPkgs.t3code
        agentPkgs.t3code-desktop
      ];
    })
  ];
}
