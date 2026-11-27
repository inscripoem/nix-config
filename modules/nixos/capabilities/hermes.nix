# Hermes — Apollo-derived self-hosted game-stream host for Moonlight,
# Artemis and Hestia. Replaced Sunshine on 2026-11-11 after the pilot
# recorded in docs/remote-desktop.md. The old capability module
# (capabilities/sunshine.nix) was deleted rather than kept behind a
# runtime switch: rollback is `git revert` + `nhs switch`, since
# ~/.config/sunshine (old state) and ~/.config/hermes (current state)
# are independent directories and the first Hermes start had already
# seeded the pairing certificate from the Sunshine one.
#
# Why Hermes won:
#   - Bidirectional text clipboard sync with Artemis-family clients rides
#     the Apollo control-stream extension; the host side shells out to
#     wl-copy / wl-paste (system wl-clipboard below), so it needs nothing
#     from the compositor beyond niri's wlr data-control protocol.
#   - VBR with single-frame VBV and the zero-copy GBM/dmabuf capture path
#     produced a visibly cleaner picture than the Sunshine wlr setup at
#     the same codec and bitrate (H.264 VAAPI on the WX 5100).
#   - Sunshine-lineage protocol and ports: existing clients reconnected
#     without re-pairing; only newly paired clients change behavior (see
#     the permission warning below).
#   The host-side alternatives comparison from the Sunshine era still
#   holds (KRDP: Wayland-only, no NixOS host path; RustDesk: no NixOS
#   host module, unattended needs a setuid hack; Parsec: no Linux host;
#   krfb: CPU-only, too laggy for HK<->SZ). Full rationale and history:
#   docs/remote-desktop.md.
#
# What this module deliberately drops with Sunshine, and why:
#   - The fake-output machinery (kernel EDID injection, connector pinning,
#     stream-mode/desk-mode handover): retired when the WX 5100 profile
#     switched to the physical monitor. Hermes-KMS could reintroduce
#     per-client virtual displays later as a separate project.
#   - `hermes --prelogin` (built-in pre-login streaming): nightly-only
#     upstream and only ever exercised on KDE+SDDM; the greeter/user
#     handoff below stays until it is proven for greetd+niri.
#   - KWIN_USE_OVERLAYS: was a kmsgrab/KWin workaround, irrelevant to
#     niri's wlr capture path.
#
# How streaming runs before login (Windows-RDP-like experience):
#   Two systemd services cooperate (architecture carried over from the
#   Sunshine module):
#     1. hermes-greeter (system, root) — starts after display-manager and
#        captures the greetd/Dux Greeter session. Artemis/Moonlight
#        connect and see the login screen.
#     2. hermes (user) — starts with graphical-session.target on login.
#        ExecStartPre stops hermes-greeter; ExecStopPost restarts it on
#        logout so the greeter is streamable for the next remote login.
#   Auto-login is enabled on this host (2026-11-17): greetd runs the user
#   session directly, `hermes-greeter` is not defined, and the login
#   keyring stays locked until a libsecret client triggers the
#   gcr-prompter dialog (see modules/nixos/desktop/display-managers.nix).
#   Both services point HOME at the user's home so the pairing
#   certificate and web-UI credentials are shared:
#   same UUID + certificate means clients see a single host regardless of
#   which service is currently streaming.
#
# Permission system warning (cost a debugging session 2026-11-11):
#   The FIRST client ever paired receives full permissions; every later
#   pairing defaults to View Streams + List Apps only — no mouse,
#   keyboard, launch, or clipboard permissions. The symptom looks like a
#   broken stream (frozen picture, dead input) but is purely permissions:
#   no input -> no desktop damage -> damage-driven capture emits no
#   frames. Grant per client in the web UI (Clients page), or patch the
#   `perm` field in ~/.config/hermes/hermes_state.json while Hermes is
#   stopped — the running process rewrites that file on exit.
#
# Clipboard: text only, 64 KiB cap, via wl-copy / wl-paste on Wayland
# (xclip on X11). The helpers are looked up on PATH, and NixOS gives every
# unit a fixed default PATH (coreutils, findutils, gnugrep, gnused,
# systemd) that excludes the system profile, so both units below append
# wl-clipboard and xclip to their PATH explicitly. Without that,
# clipboard_available() is false and get/set fail silently. niri provides
# the wlr data-control protocol the helpers talk to.

{
  config,
  lib,
  pkgs,
  vars,
  ...
}:
let
  cfg = config.modules.capabilities.hermes;
  hermes = pkgs.hermes;
  greeterMode = !cfg.prelogin;

  # Out-of-tree virtual-display kernel module, built against THIS host's
  # kernel package set (kernelModuleMakeFlags carries the matching
  # KBUILD_OUTPUT and toolchain flags and lives on the linuxPackages set,
  # not on top-level pkgs).
  hermesKms = pkgs.callPackage ../../../pkgs/hermes-kms {
    inherit (config.boot.kernelPackages) kernel kernelModuleMakeFlags;
  };

  # The greeter wrapper polls the compositor's IPC for output readiness;
  # use the same niri build the greeter session runs so the IPC protocol
  # always matches. pkgs.niri is the fallback for hosts without the niri
  # module imported.
  niriBin = config.programs.niri.package or pkgs.niri;

  # The greeter runs as root outside any user session: with
  # greeterWaylandUser set it waits for that session's Wayland socket and
  # captures it with wlr-screencopy (KMS capture hits EGL_BAD_MATCH when
  # importing the root capture frame on this host); without it, root KMS
  # capture is the fallback (root's default capability set suffices — no
  # setcap wrapper, unlike Sunshine which needed one for the *user*
  # service's KMS path).
  greeterCapture = if cfg.greeterWaylandUser == null then "kms" else "wlr";

  # Declarative settings, passed explicitly to both services so the web UI
  # stays out of the configuration path. The greeter adds a capture
  # override (it cannot inherit the user session's wlr socket) and, after
  # probing, the connector name. `virtual_display_backend = none` streams
  # the session's own output — no EVDI or Hermes-KMS driver involved; the
  # capability is independent of those backends. Sunlight-era `vk_tune`
  # is gone: Hermes does not recognize the key.
  hermesSettings = {
    capture = "wlr";
    # `hermes_kms` streams a virtual connector created by the out-of-tree
    # driver (per-client resolution, physical layout untouched); `none`
    # streams an output the session already has. The backend only matters
    # when a session asks for a virtual display.
    virtual_display_backend = if cfg.virtualDisplay.enable then "hermes_kms" else "none";
  };
  hermesConfigFile =
    (pkgs.formats.keyValue { }).generate "hermes.conf" hermesSettings;

  # HOME points at the user's home (not root's) so the greeter shares the
  # user service's pairing certificate — see the header.
  #
  # The connector probe mirrors niri's automatic placement (alphabetically
  # first connected output hosts the greeter UI), so the greeter streams
  # the output that actually carries the login screen. An unmatched or
  # empty probe degrades to Hermes' first-monitor default with a journal
  # warning, never a hard failure.
  hermesGreeterWrapper = pkgs.writeShellScript "hermes-greeter" ''
    set -eu
    export HOME="/home/${vars.username}"
    export XDG_CONFIG_HOME="$HOME/.config"

    ${lib.optionalString (cfg.greeterWaylandUser != null) ''
      greeter_uid="$(${pkgs.coreutils}/bin/id -u ${lib.escapeShellArg cfg.greeterWaylandUser})"
      runtime_dir="/run/user/$greeter_uid"
      wayland_display=""
      deadline=$((SECONDS + 180))
      while (( SECONDS < deadline )); do
        for candidate in "$runtime_dir"/wayland-*; do
          [ -S "$candidate" ] || continue
          wayland_display="''${candidate##*/}"
          break
        done
        [ -n "$wayland_display" ] && break
        ${pkgs.coreutils}/bin/sleep 0.2
      done
      if [ -z "$wayland_display" ]; then
        echo "hermes-greeter: greeter Wayland socket did not appear under $runtime_dir" >&2
        exit 1
      fi
      export XDG_RUNTIME_DIR="$runtime_dir"
      export WAYLAND_DISPLAY="$wayland_display"
      export XDG_SESSION_TYPE="wayland"

      # niri binds its Wayland socket before the DRM connector scan
      # finishes, and Hermes initializes its wlr capture ONCE per process:
      # an empty monitor list at startup (observed 2026-11-12 01:00 —
      # Hermes connected 1 s after the greeter session opened and streamed
      # "no display" until handoff) is sticky for every later client. Wait
      # until the compositor's IPC reports at least one output before
      # handing over; the binary below is the same niri the greeter runs.
      ipc_socket=""
      for candidate in "$runtime_dir"/niri.*.sock; do
        [ -S "$candidate" ] || continue
        ipc_socket="$candidate"
        break
      done
      if [ -n "$ipc_socket" ]; then
        export NIRI_SOCKET="$ipc_socket"
        deadline_outputs=$((SECONDS + 120))
        while : ; do
          if ${niriBin}/bin/niri msg --json outputs 2>/dev/null \
            | ${pkgs.gnugrep}/bin/grep -q '"'; then
            break
          fi
          (( SECONDS < deadline_outputs )) || {
            echo "hermes-greeter: greeter compositor reported no outputs within 120s" >&2
            exit 1
          }
          ${pkgs.coreutils}/bin/sleep 0.5
        done
      fi
    ''}

    real="$(for c in /sys/class/drm/card*-*; do
      [ "$(cat "$c/status" 2>/dev/null)" = connected ] || continue
      name="''${c##*/}"
      echo "''${name#*-}"
      break
    done)"

    if [ -n "$real" ]; then
      exec ${hermes}/bin/hermes ${hermesConfigFile} "capture=${greeterCapture}" "output_name=$real" "$@"
    fi
    exec ${hermes}/bin/hermes ${hermesConfigFile} "capture=${greeterCapture}" "$@"
  '';

  # Watchdog for two failure modes: the startup hang (either service
  # hangs mid-init without exiting — port 47984 never binds) and the
  # HTTPS accept-loop wedge (the listener stays bound but stops accepting,
  # so TLS handshakes go unanswered while 47989/47990 keep working;
  # observed 2026-11-17 21:59–22:18). In both cases Restart=on-failure
  # never fires and the host is unreachable until manual intervention.
  #
  # The health signal is a completed TLS handshake on 47984, not a bare
  # TCP connect: when the accept loop wedges, the kernel still finishes
  # the three-way handshake into the listen backlog, so /dev/tcp reports
  # the port as open. The pairing port requires a client certificate
  # (OpenSSL answers "alert certificate required"), but it prints
  # CONNECTION ESTABLISHED after the ServerHello, which is enough to
  # prove the accept path is alive.
  #
  # A timer-driven health check restarts whichever service is active,
  # unready past 120s (normal init finishes in under a minute). Inactive
  # services are left alone — auto-restarting cannot fix a broken unit,
  # and the user unit's startLimit (5 per 500s) bounds the restart loop;
  # after it trips the watchdog sees a failed unit and stands down.
  hermesWatchdog = pkgs.writeShellScript "hermes-watchdog" ''
    set -u

    tls_ready() {
      ${pkgs.coreutils}/bin/timeout -k 2 5 \
        ${lib.getBin pkgs.openssl}/bin/openssl s_client \
        -connect 127.0.0.1:47984 -brief </dev/null 2>&1 \
        | ${pkgs.gnugrep}/bin/grep -q "CONNECTION ESTABLISHED"
    }

    # $1 = unit name; 0 when it is active, unready, and stale (>120s
    # since activation).
    service_hung() {
      systemctl is-active --quiet "$1" || return 1
      tls_ready && return 1
      local enter now age
      enter=$(systemctl show "$1" -p ActiveEnterTimestampMonotonic --value)
      [ -n "$enter" ] && [ "$enter" -gt 0 ] || return 1
      now=$(awk '{print int($1 * 1000000)}' /proc/uptime)
      age=$((now - enter))
      [ "$age" -gt 120000000 ]
    }

    # The user service wins any ambiguity: restarting it also re-runs
    # its ExecStartPre, which stops a stray greeter.
    if systemctl --user is-active --quiet hermes.service; then
      if service_hung hermes.service; then
        echo "watchdog: hermes unready past 120s (47984 TLS handshake failed), restarting"
        systemctl --user restart hermes.service
      fi
      exit 0
    fi
    if service_hung hermes-greeter.service; then
      echo "watchdog: hermes-greeter unready past 120s (47984 TLS handshake failed), restarting"
      # Allowed without a password by the polkit rule above.
      systemctl restart hermes-greeter.service
    fi
  '';

  # The greeter hands the streaming ports over asynchronously, so a fixed
  # pause is not a guarantee: on 2026-11-26 19:19:47 the user service found
  # 47984/47989 still bound 6 s after the greeter had been deactivated, and
  # Hermes treats a bind failure as fatal (it raises the shutdown event and
  # then sits half-initialized with only 47990 listening). Wait for every
  # port Hermes binds instead, bounded so a persistent holder fails the unit
  # visibly rather than producing a half-dead service. SO_REUSEADDR is set
  # before every bind, so only a live LISTEN socket conflicts — sockets in
  # TIME_WAIT do not need to be waited out.
  hermesPortWait = pkgs.writeShellScript "hermes-port-wait" ''
    set -u
    held() {
      ${pkgs.iproute2}/bin/ss -Hltn \
        | ${pkgs.gawk}/bin/awk '{print $4}' \
        | ${pkgs.gnugrep}/bin/grep -qE ':(47984|47989|47990|48010)$'
    }
    deadline=$((SECONDS + 30))
    while held; do
      if (( SECONDS >= deadline )); then
        echo "hermes-port-wait: streaming ports still held after 30 s:" >&2
        ${pkgs.iproute2}/bin/ss -ltnp \
          | ${pkgs.gnugrep}/bin/grep -E ':(47984|47989|47990|48010)' >&2 || true
        exit 1
      fi
      ${pkgs.coreutils}/bin/sleep 1
    done
  '';

in
{
  options.modules.capabilities.hermes = {
    enable = lib.mkEnableOption "Moonlight/Artemis game streaming via Hermes";

    virtualDisplay = {
      enable = lib.mkEnableOption ''
        the hermes-kms virtual-display backend: the out-of-tree DRM/KMS
        module provides a connector that niri adopts as a normal hotplug
        and Hermes drives at the client's negotiated resolution, leaving
        the physical monitor layout untouched. Needs a reboot after
        enabling (module load). Rollback: flip this off — the backend
        falls back to streaming the session's own output.
      '';
    };

    prelogin = lib.mkEnableOption ''
      upstream's prelogin mode: hermes starts at boot with the user
      manager and streams the greetd login screen through the hermes-kms
      virtual display, carrying on into the desktop without breaking the
      client connection. Replaces the greeter/user dual-service handoff
      (which breaks the stream for ~5-8s at login). Experimental
      upstream: only ever run on KDE+SDDM; greetd+dms-greeter(niri) is
      untested. Requires virtualDisplay.enable. The service then reads
      the default-path config (~/.config/hermes/hermes.conf), so keep
      virtual_display_backend = hermes_kms in that file. Rollback:
      disable this, nhs switch.
    '';

    greeterWaylandUser = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        User that owns the pre-login greeter's Wayland runtime directory.
        When set, the greeter service waits for that user's wayland-*
        socket and captures it with wlr-screencopy instead of root KMS
        capture (root KMS hits EGL_BAD_MATCH importing the root capture
        frame on this host).
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion =
          cfg.greeterWaylandUser == null
          || builtins.hasAttr cfg.greeterWaylandUser config.users.users;
        message = ''
          modules.capabilities.hermes.greeterWaylandUser must name an
          existing system user when set.
        '';
      }
    ];

    # Virtual input devices: libvirtualhid creates the streamed pointer,
    # keyboard and touch devices through /dev/uinput and /dev/uhid; the
    # package's udev rules (60-hermes.rules) grant the active-seat user
    # access and tag libvirtualhid-created HID parents.
    hardware.uinput.enable = true;
    services.udev.packages =
      [ hermes ] ++ lib.optionals cfg.virtualDisplay.enable [ hermesKms ];

    # hermes-kms virtual display: static card at boot with the connector
    # disconnected (`initial_enabled=0` — an unowned connected connector
    # would extend the desktop onto a dead canvas), module loaded at boot,
    # render-node udev rules from the driver package. niri adopts the
    # connector as a normal monitor hotplug when a stream owns it.
    boot.extraModulePackages = lib.mkIf cfg.virtualDisplay.enable [ hermesKms ];
    boot.kernelModules = lib.mkIf cfg.virtualDisplay.enable [ "hermes_kms" ];
    boot.extraModprobeConfig = lib.mkIf cfg.virtualDisplay.enable ''
      options hermes_kms initial_enabled=0 outputs=1
    '';

    environment.systemPackages = [
      hermes
      # Text clipboard sync — hermes shells out to wl-copy / wl-paste and
      # looks them up on PATH. The system-wide install serves interactive
      # use; the service units cannot see it, so both unit paths append
      # the helper packages explicitly (see the header).
      pkgs.wl-clipboard
    ];

    # Moonlight/Artemis streaming ports (Sunshine lineage): 47984 HTTPS
    # pairing/API, 47989 HTTP/RTSP, 47990 HTTPS web UI, 48010 RTSP;
    # 47998/47999/48000 UDP for video, control and audio. mDNS discovery
    # rides the lan class's avahi instance — not re-declared here.
    networking.firewall = {
      allowedTCPPorts = [
        47984
        47989
        47990
        48010
      ];
      allowedUDPPorts = [
        47998
        47999
        48000
      ];
    };

    # Greeter session compositor config. compositor.customConfig REPLACES
    # the upstream embedded template (dux-greeter v2.0.0
    # core/internal/config/embedded/niri-greeter.kdl — copied verbatim
    # below, re-sync if that template ever grows new session essentials);
    # dms-greeter appends its own spawn-at-startup for the greeter UI on
    # top. The greeter session has no idle daemon, so nothing ever
    # DPMS-blanks it — the pre-login stream stays live indefinitely.
    services.displayManager.dux-greeter.compositor.customConfig = ''
      hotkey-overlay {
          skip-at-startup
      }
      environment {
          DMS_RUN_GREETER "1"
      }
      input {
          keyboard {
              xkb {
              }
              numlock
          }
          touchpad {
              tap
              natural-scroll
          }
          mouse {
          }
          trackpoint {
          }
      }
      gestures {
          hot-corners {
              off
          }
      }
      layout {
          background-color "#000000"
      }
    '';

    # Root system service: streams the greeter before any user logs in.
    # greetd registers the display-manager.service alias (see the NixOS
    # greetd module), so the requires/after dependency holds unchanged.
    # Defined only while a greeter session exists. With auto-login, greetd
    # runs the user session directly, so there is no greeter to capture;
    # omitting the attribute keeps an ExecStart-less stub out of
    # systemd.units instead of relying on a false `lib.mkIf` on the value.
    # Both directions are driven by autoLogin.enable alone; toggling that
    # option needs no edits here or in hosts/briefcase/gpu/amd-polaris.nix.
    systemd.services =
      lib.mkIf
        (!config.services.displayManager.autoLogin.enable && !cfg.prelogin) {
        hermes-greeter = {
          description = "Hermes — pre-login greeter stream";
          requires = [ "display-manager.service" ];
          after = [ "display-manager.service" ];
          wantedBy = [ "multi-user.target" ];

          # Clipboard helpers are PATH lookups; the system unit's generated
          # PATH is NixOS' restricted default, so append them here as well
          # (see the header).
          path = lib.mkAfter [
            pkgs.wl-clipboard
            pkgs.xclip
          ];
          serviceConfig = {
            User = "root";
            Group = "root";
            ExecStartPre = "${pkgs.coreutils}/bin/sleep 2";
            ExecStart = hermesGreeterWrapper;
            Restart = "on-failure";
            # The wrapper exits 1 when the greeter session has no Wayland
            # socket (for example during a user-session handoff or logout).
            # Restarting that state every five seconds creates a DRM/capture
            # restart storm; leave the unit failed until the handoff
            # explicitly starts it again.
            RestartPreventExitStatus = 1;
            RestartSec = "5s";
          };
        };
      };

    # Polkit rule: allow the logged-in user to stop/start hermes-greeter
    # from the user service's ExecStartPre/ExecStopPost without a
    # password prompt. Without this, the handoff fails because a
    # non-privileged user cannot manage a system-level systemd unit.
    security.polkit.extraConfig = ''
      polkit.addRule(function(action, subject) {
        if (action.id == "org.freedesktop.systemd1.manage-units" &&
            action.lookup("unit") == "hermes-greeter.service" &&
            subject.isInGroup("users")) {
          return polkit.Result.YES;
        }
      });
    '';

    # User service: streams the logged-in niri session over the direct
    # wlr-screencopy socket (no XDG Portal approval prompt). Handoff with
    # the greeter: on start, stop the greeter so the two never fight over
    # the DRM output; on stop (logout), bring the greeter back for the
    # next remote login. The port wait that follows the stop lets the old
    # process release the streaming ports before the new one binds.
    systemd.user.services.hermes = {
      description = "Hermes — desktop stream host";
      # prelogin: start at boot with the user manager (no graphical
      # session exists yet) and stay running across session transitions,
      # so the client connection carries from the login screen into the
      # desktop without a break.
      wantedBy = lib.optionals cfg.prelogin [ "default.target" ]
        ++ lib.optionals (!cfg.prelogin) [ "graphical-session.target" ];
      partOf = lib.optionals (!cfg.prelogin) [ "graphical-session.target" ];
      wants = lib.optionals (!cfg.prelogin) [ "graphical-session.target" ];
      after = lib.optionals (!cfg.prelogin) [ "graphical-session.target" ];

      startLimitIntervalSec = 500;
      startLimitBurst = 5;

      # Clipboard helpers are PATH lookups; the unit's generated PATH is
      # NixOS' restricted default, so append the helpers here (see the
      # header).
      path = lib.mkAfter [
        pkgs.wl-clipboard
        pkgs.xclip
      ];

      # Both hermes-kms capture paths currently die on the re-exported
      # linear scanout buffer under niri (zero-copy: radeonsi EGL import
      # fails EGL_BAD_ALLOC 0x3003; CPU-copy: mmap EPERM — see
      # docs/remote-desktop.md section 3). Once the driver-side mmap/export
      # handling is fixed, upstream's HERMES_KMS_FORCE_CPU_COPY=1 is the
      # escape hatch to exercise the CPU-copy path.

      serviceConfig = {
        ExecStart = "${hermes}/bin/hermes ${hermesConfigFile}";
        ExecStartPre = lib.optionals
          (!config.services.displayManager.autoLogin.enable && !cfg.prelogin) [
          "${pkgs.systemd}/bin/systemctl stop hermes-greeter.service"
          hermesPortWait
        ];
        ExecStopPost = lib.optionals
          (!config.services.displayManager.autoLogin.enable && !cfg.prelogin) [
          "${pkgs.systemd}/bin/systemctl start hermes-greeter.service"
        ];
        Restart = "on-failure";
        # Hermes aborts itself 10 s after SIGTERM when a client session is
        # still attached ("Fatal: 10 seconds passed ... Forcing shutdown",
        # SIGTRAP, observed 2026-11-12 02:53 during an `nhs` restart). The
        # abort writes a core dump and marks the unit `core-dump` for a
        # condition the process cannot recover from anyway. Stop it with
        # SIGKILL one second earlier so the teardown path ends cleanly.
        TimeoutStopSec = "9s";
        RestartSec = "5s";
      };
    };

    systemd.user.services.hermes-watchdog = {
      unitConfig.Description = "Health check for the Hermes user/greeter services";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = hermesWatchdog;
      };
    };
    systemd.user.timers.hermes-watchdog = {
      unitConfig.Description = "Periodic Hermes health check";
      timerConfig = {
        OnBootSec = "3min";
        OnUnitActiveSec = "2min";
        Unit = "hermes-watchdog.service";
      };
      wantedBy = [ "timers.target" ];
    };
  };
}
