{
  pkgs,
  ...
}:

# PC-side half of the briefcase-watchdog system (firmware lives in
# ~/dev/briefcase-watchdog). Three pieces:
#
# 1. netconsole — every kernel printk line streams via UDP to the ESP32-C3
#    (192.168.0.90:6666), which keeps them in a flash ring buffer. This is
#    the only camera that survives a silent freeze followed by a hard power
#    cut: the journal dies with the machine, the flash on the ESP32 does not.
#    Modern kernels removed the boot parameter; targets are configured via
#    configfs (fileSystems entry below) by the netconsole-setup oneshot.
# 2. loglevel 4 → 7 — WARNING-only console output was part of why 17+
#    freezes left no trace. Info-level lines now reach the console (and
#    therefore netconsole) too.
# 3. heartbeat service — a UDP "HB seq=... up=...s" packet every 30 s keeps
#    the ESP32's watchdog fed. On service stop (part of every shutdown and
#    reboot cascade) ExecStop sends "BYE", which disarms the ESP32's auto
#    recovery so a clean shutdown is not mistaken for a freeze.

let
  esp32 = "192.168.0.90";
  port = 6666;

  heartbeatScript = pkgs.writers.writePython3 "briefcase-heartbeat" { } ''
    import socket
    import time

    TARGET = ("${esp32}", ${toString port})
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    seq = 0
    while True:
        seq += 1
        up = int(time.clock_gettime(time.CLOCK_BOOTTIME))
        sock.sendto(f"HB seq={seq} up={up}s\n".encode(), TARGET)
        time.sleep(30)
  '';

  # Runs after the heartbeat process is killed during the shutdown cascade.
  byeScript = pkgs.writers.writePython3 "briefcase-heartbeat-bye" { } ''
    import socket

    socket.socket(socket.AF_INET, socket.SOCK_DGRAM).sendto(
        b"BYE\n", ("${esp32}", ${toString port})
    )
  '';

  netconsoleSetup = pkgs.writers.writeBash "netconsole-setup" ''
    set -eu
    # The stock sys-kernel-config.mount skips itself whenever the configfs
    # module is already loaded — the steady state on this machine — so the
    # mount is done here instead of via fileSystems.
    ${pkgs.util-linux}/bin/mountpoint -q /sys/kernel/config ||
        ${pkgs.util-linux}/bin/mount -t configfs configfs /sys/kernel/config
    mkdir -p /sys/kernel/config/netconsole/target0
    # A target can persist across configfs unmount/remount while enabled,
    # and netconsole rejects attribute writes on an enabled target —
    # disable first (no-op on a fresh target).
    echo 0 > /sys/kernel/config/netconsole/target0/enabled 2>/dev/null || true
    # dev_name is resolved from the default route: the wired NIC's name
    # shifts with PCIe topology (the 2026-11-27 GPU swap moved enp5s0 ->
    # enp7s0), and local_ip stays unset so the target binds to whatever
    # address that interface has — a DHCP lease change does not break it.
    # The destination must stay numeric: the kernel cannot resolve names
    # (mDNS covers the web console, not this). Positional parsing only —
    # the systemd unit PATH has no awk.
    set -- $(${pkgs.iproute2}/bin/ip route show default)
    dev=$5
    echo "$dev" > /sys/kernel/config/netconsole/target0/dev_name
    echo ${esp32} > /sys/kernel/config/netconsole/target0/remote_ip
    echo ${toString port} > /sys/kernel/config/netconsole/target0/remote_port
    echo 1 > /sys/kernel/config/netconsole/target0/enabled
  '';
in
{
  # The module is loaded declaratively (systemd-modules-load at boot; on a
  # live switch it is already loaded). The setup service below must not
  # modprobe itself — kmod is not in the unit's PATH.
  boot.kernelModules = [ "netconsole" ];

  # Info-level console output for the freeze forensics (default 4 =
  # WARNING-only). Set via the option, not a raw kernelParam — NixOS appends
  # its own loglevel=<consoleLogLevel> near the end of the cmdline and a
  # duplicate raw param would lose to it.
  boot.consoleLogLevel = 7;

  systemd.services.netconsole-setup = {
    description = "Configure the netconsole target for the ESP32 freeze camera";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = netconsoleSetup;
    };
  };

  # The ESP32 watchdog pings 192.168.0.235 (its fallback target — mDNS is
  # not advertised on this machine). The 2026-11-27 2.5G NIC swap gave the
  # machine a new MAC and a fresh DHCP lease, so pin the historical address
  # as a secondary on whatever interface currently holds a 192.168.0.0/24
  # address. Idempotent; survives interface renames.
  networking.localCommands = ''
    dev=$(${pkgs.iproute2}/bin/ip -o -4 addr show scope global |
      awk '$4 ~ /^192\.168\.0\./ {print $2; exit}' | head -1)
    if [ -n "$dev" ]; then
      ${pkgs.iproute2}/bin/ip addr add 192.168.0.235/24 dev "$dev" 2>/dev/null || true
    fi
  '';

  systemd.services.briefcase-heartbeat = {
    description = "briefcase-watchdog heartbeat (ESP32 freeze watchdog)";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "simple";
      ExecStart = heartbeatScript;
      ExecStop = byeScript;
      Restart = "always";
      RestartSec = "10s";
    };
  };

  # Suspend is not a shutdown — no BYE would fire, and heartbeat and ping
  # both die in S3, so the watchdog would fight the sleep with its recovery
  # sequence. Send BYE before sleep; the heartbeat re-arms the board after
  # resume.
  systemd.services.systemd-suspend.serviceConfig.ExecStartPre = byeScript;

  # The OTA uploader's reverse connection: espota invites the board over
  # UDP :3232, then the board opens a TCP connection BACK to the host at
  # this port. Without this entry the firewall rejects it and every
  # wireless flash times out with "No response from device".
  networking.firewall.allowedTCPPorts = [ 42424 ];

  # Outbound-only UDP, nothing else to open in the firewall.
}
