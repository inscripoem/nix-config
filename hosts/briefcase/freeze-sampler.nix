{ pkgs, ... }:

# Forensics for the silent hard freezes: one TSV row every 2 s with the
# machine state at that instant — CPU/GPU power, journald's scheduler state,
# NVMe write/discard counters, btrfs pending discard, and the default
# route's NIC error counters. Rows are fsynced, so when the machine stops
# dead the last row is the last observation before it stopped. See
# docs/hard-hang-cstate.md.
let
  logDir = "/var/log/freeze-sampler";

  freezeSampler = pkgs.writeText "freeze-sampler.py" ''
    import glob
    import os
    import shutil
    import time

    LOG = "${logDir}/last.log"
    INTERVAL = 2
    MAX_BYTES = 2 * 1024 * 1024
    ARCHIVE_KEEP = 5

    HEADER = (
        "ts\tuptime_s\tload1\tc1_us\tc2_us\tc3_us\tcpu_temp_mc\t"
        "gpu_cur_mhz\tgpu_act_mhz\trc6_ms\tthrottle\tgpu_energy_uj\t"
        "gpu_temp_mc\tgpu_fan_rpm\tnvme0_temp_mc\tnvme1_temp_mc\t"
        "root_disk\troot_disk_writes\troot_disk_write_sectors\t"
        "root_disk_in_flight\troot_disk_discard_ops\troot_disk_discard_sectors\t"
        "journald_state\tjournald_wchan\tbtrfs_discardable_bytes\t"
        "net_dev\tnet_rx_err\tnet_tx_err\tnet_rx_drop\tnet_tx_drop\t"
        "net_carrier_changes\n"
    )


    def read(path, default=""):
        try:
            with open(path) as handle:
                return handle.read().strip()
        except OSError:
            return default


    def first(paths, default=""):
        for path in paths:
            value = read(path)
            if value:
                return value
        return default


    def hwmon_attr(sensor, attr, default=""):
        for base in glob.glob("/sys/class/hwmon/hwmon*"):
            if read(os.path.join(base, "name")) == sensor:
                value = read(os.path.join(base, attr))
                if value:
                    return value
        return default


    def gpu_attr(attr, default=""):
        value = first(glob.glob("/sys/class/drm/card[0-9]*/gt/gt0/" + attr), "")
        if value:
            return value

        # amdgpu exposes the selected DPM level rather than i915's RPS files.
        # The i915-only rc6/throttle columns stay zero on Polaris, while
        # temperature, fan, and the selected clock remain observable.
        if attr in ("rps_cur_freq_mhz", "rps_act_freq_mhz"):
            for path in glob.glob("/sys/class/drm/card[0-9]*/device/pp_dpm_sclk"):
                for line in read(path).splitlines():
                    if line.rstrip().endswith("*"):
                        return line.split(":", 1)[1].replace("Mhz", "").replace("*", "").strip()
        return default


    def gpu_hwmon_attr(attr, default=""):
        paths = glob.glob("/sys/class/drm/card[0-9]*/device/hwmon/hwmon*/" + attr)
        return first(paths, default)


    def nvme_temp(index):
        paths = glob.glob("/sys/class/nvme/nvme" + str(index) + "/hwmon*/temp1_input")
        return first(paths, "0")


    def cpu_idle(state):
        path = "/sys/devices/system/cpu/cpu0/cpuidle/state" + str(state) + "/time"
        return read(path, "0")


    _JOURNALD_PID = ""


    def root_disk():
        # The kernel's NVMe enumeration order is not stable across boots
        # (nvme0n1/nvme1n1 have swapped more than once), so resolve the
        # whole disk that backs "/" instead of hard-coding a device name.
        # btrfs reports an anonymous st_dev for the filesystem itself, so
        # take the source device from the mount table and resolve the
        # partition's rdev.
        source = ""
        for line in read("/proc/self/mounts").splitlines():
            parts = line.split()
            if len(parts) >= 2 and parts[1] == "/":
                source = parts[0]
                break
        if not source:
            return ""
        try:
            st = os.stat(source)
            dev = os.path.realpath(
                "/sys/dev/block/%d:%d" % (os.major(st.st_rdev), os.minor(st.st_rdev))
            )
            return os.path.basename(os.path.dirname(dev))
        except OSError:
            return ""


    def disk_stat():
        name = root_disk()
        if not name:
            return ["", "0", "0", "0", "0", "0"]
        parts = read("/sys/block/" + name + "/stat").split()
        if len(parts) < 14:
            return [name, "0", "0", "0", "0", "0"]
        # writes completed, sectors written, in-flight I/O,
        # discards completed, sectors discarded
        return [name, parts[4], parts[6], parts[8], parts[11], parts[13]]


    def journald_pid():
        global _JOURNALD_PID
        # comm is truncated to TASK_COMM_LEN - 1 (15) characters, so the
        # process shows up as "systemd-journal", not "systemd-journald".
        if _JOURNALD_PID and read("/proc/" + _JOURNALD_PID + "/comm").startswith("systemd-journal"):
            return _JOURNALD_PID
        _JOURNALD_PID = ""
        for entry in os.listdir("/proc"):
            if entry.isdigit() and read("/proc/" + entry + "/comm").startswith("systemd-journal"):
                _JOURNALD_PID = entry
                break
        return _JOURNALD_PID


    def journald_state():
        pid = journald_pid()
        if not pid:
            return ["?", "?"]
        stat = read("/proc/" + pid + "/stat")
        state = "?"
        if ")" in stat:
            tail = stat[stat.rfind(")") + 1:].split()
            if tail:
                state = tail[0]
        return [state, read("/proc/" + pid + "/wchan") or "?"]


    def btrfs_discardable():
        total = 0
        for path in glob.glob("/sys/fs/btrfs/*/discard/discardable_bytes"):
            value = read(path)
            if value.isdigit():
                total += int(value)
        return str(total)


    def default_netdev():
        for line in read("/proc/net/route").splitlines()[1:]:
            parts = line.split()
            if len(parts) > 1 and parts[1] == "00000000":
                return parts[0]
        return ""


    def net_stats():
        dev = default_netdev()
        if not dev:
            return ["", "0", "0", "0", "0", "0"]
        base = "/sys/class/net/" + dev + "/statistics/"
        return [
            dev,
            read(base + "rx_errors", "0"),
            read(base + "tx_errors", "0"),
            read(base + "rx_dropped", "0"),
            read(base + "tx_dropped", "0"),
            read("/sys/class/net/" + dev + "/carrier_changes", "0"),
        ]


    def sample():
        uptime = read("/proc/uptime", "0 0").split()[0]
        load1 = read("/proc/loadavg", "0").split()[0]
        fields = [
            time.strftime("%Y-%m-%dT%H:%M:%S%z"),
            uptime,
            load1,
            cpu_idle(1),
            cpu_idle(2),
            cpu_idle(3),
            hwmon_attr("coretemp", "temp1_input", "0"),
            gpu_attr("rps_cur_freq_mhz", "0"),
            gpu_attr("rps_act_freq_mhz", "0"),
            gpu_attr("rc6_residency_ms", "0"),
            gpu_attr("throttle_reason_status", "0"),
            gpu_hwmon_attr("energy1_input", "0"),
            gpu_hwmon_attr("temp1_input", "0"),
            gpu_hwmon_attr("fan1_input", "0"),
            nvme_temp(0),
            nvme_temp(1),
            *disk_stat(),
            *journald_state(),
            btrfs_discardable(),
            *net_stats(),
        ]
        return "\t".join(fields) + "\n"


    def rotate():
        try:
            if os.path.getsize(LOG) > MAX_BYTES:
                # Shift the previous rotation so a boot longer than two
                # 2 MiB chunks keeps its middle, then start a fresh LOG
                # with the header (append alone would drop the columns).
                if os.path.exists(LOG + ".1"):
                    os.replace(LOG + ".1", LOG + ".2")
                os.replace(LOG, LOG + ".1")
                with open(LOG, "w") as handle:
                    handle.write(HEADER)
        except OSError:
            pass


    def archive_previous_boot():
        # Rename the finished boot's log to a stamped archive instead of
        # letting the next rotation overwrite it. A boot longer than
        # MAX_BYTES rotates; .1/.2 hold the older chunks and LOG the tail.
        # Concatenate all of them so the archive keeps the whole boot
        # (header included) instead of dropping the pre-rotation part.
        try:
            log_dir = os.path.dirname(LOG)
            parts = [LOG + ".2", LOG + ".1", LOG]
            if any(os.path.exists(p) and os.path.getsize(p) > len(HEADER) for p in parts):
                stamp = time.strftime("%Y%m%d-%H%M%S")
                archive = os.path.join(log_dir, "boot-%s.log" % stamp)
                with open(archive, "wb") as out:
                    for part in parts:
                        if os.path.exists(part):
                            with open(part, "rb") as src:
                                shutil.copyfileobj(src, out)
                for part in parts:
                    try:
                        os.unlink(part)
                    except OSError:
                        pass
            archives = sorted(glob.glob(os.path.join(log_dir, "boot-*.log")))
            for path in archives[:-ARCHIVE_KEEP]:
                os.unlink(path)
            for part in (LOG + ".2", LOG + ".1"):
                try:
                    os.unlink(part)
                except OSError:
                    pass
            with open(LOG, "w") as handle:
                handle.write(HEADER)
        except OSError:
            pass


    def main():
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        archive_previous_boot()
        if not os.path.exists(LOG):
            with open(LOG, "w") as handle:
                handle.write(HEADER)
        while True:
            rotate()
            with open(LOG, "a") as handle:
                handle.write(sample())
                handle.flush()
                os.fsync(handle.fileno())
            time.sleep(INTERVAL)


    if __name__ == "__main__":
        main()
  '';
in
{
  systemd.tmpfiles.rules = [
    "d ${logDir} 0755 root root -"
  ];

  systemd.services.freeze-sampler = {
    description = "Sample machine state for hard-freeze forensics";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      ExecStart = "${pkgs.python3}/bin/python3 ${freezeSampler}";
      Restart = "always";
      RestartSec = "5s";
      Nice = 19;
      IOSchedulingClass = "idle";
    };
  };
}
