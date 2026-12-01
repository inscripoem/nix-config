# H410 idle hard hangs

Historical record for the retired H410 platform, replaced 2026-10-26 —
see [Resolution](#resolution-2026-10-26) at the end. The section
[Reusing the H410 + i3-10105F hardware](#reusing-the-h410--i3-10105f-hardware)
preserves the configuration that platform requires.

`briefcase` (MAXSUN MS-TZZ H410M, i3-10105F) had idle/locked-screen freezes
with both the Quadro P620 and Intel Arc A380. Recorded incidents left no
useful kernel panic, pstore entry, or coredump.

The working hypothesis is a platform power-management problem involving CPU
idle states or the PCIe path. The absence of logs and occurrence across GPUs
support investigating the platform; they do not prove an exact electrical
failure or rule out RAM, firmware, and other hardware faults.

## Mitigations (removed 2026-10-26, see Resolution)

| Location | Setting | Reason |
|---|---|---|
| [Host module](../hosts/briefcase/default.nix) | `intel_idle.max_cstate=1` | Restrict deep CPU idle states |
| [Arc profile](../hosts/briefcase/gpu/intel-arc-a380.nix) | `pcie_port_pm=off` | Disable PCIe port runtime power management |
| Arc profile | Forced ASPM parameters removed | Avoid the aggressive policy used during power tuning |
| [Host module](../hosts/briefcase/default.nix) | `RuntimeWatchdogSec=30s`, `intel_oc_wdt` blacklisted | Feed the PCH iTCO watchdog so a whole-machine hang auto-resets |

The CPU restriction was added on 2026-07-15. A freeze recurred on 2026-08-03
after about seven hours of idle despite the restriction being active. PCIe
port runtime PM was then disabled and forced ASPM removed. Another freeze
recurred on 2026-09-22 around 12:02 after eight days of uptime, with the same
signature: the journal stops mid-write, no kernel panic, and pstore stays
empty. None of the existing mitigations had blocked it, so the iTCO runtime
watchdog was added afterwards as a recovery-only last line of defense — it
restarts the box but neither observes nor fixes the underlying fault. See the
[power measurements](intel-arc-a380-power.md) for the small saving abandoned
by that change.

Removing forced ASPM is not the same as explicitly disabling all firmware
ASPM behavior. Inspect the running link state when testing this hypothesis.

## Historical observations

These observations come from the July–August 2026 investigation. They are
comparison points for a recurrence, not fresh measurements or proof of a cause.

| Observation | Diagnostic significance |
|---|---|
| On the August 3 recurrence, cpuidle exposed only `POLL` and `C1_ACPI` | The CPU idle restriction was active, but did not prevent every freeze |
| `/sys/bus/pci/devices/0000:01:00.0/power/control` was `auto` on the GPU-path switch | PCIe port runtime PM remained enabled before the second mitigation |
| Forced ASPM with `powersupersave` had enabled link state L1 | CPU idle limits did not also disable PCIe low-power policies |
| Quadro P620 and Arc runs, across kernels 6.18.5 and 7.1.3, ended with similar silent freezes | Investigation extended beyond a single GPU driver or system generation |
| Searches found no NVIDIA Xid, i915 hang/reset, disk I/O, MCE, or EDAC errors | The available logs did not identify a failing component; memory testing was still outstanding |
| Recorded normal-load temperatures were CPU 50–52 °C, NVMe 52 °C, GPU 47 °C | No overheating was observed in those samples; they were not measurements at the instant of failure |

Device addresses can change after hardware changes. Confirm the PCIe topology
before comparing the recorded switch path with a new boot.

### The GPU-path PCIe switch is inside the Arc card

The `0000:01:00.0` "switch" in the table above is not an adapter, riser, or
motherboard component: Intel Arc GPUs integrate a PCIe switch on the card
itself. A kernel patch by Ilpo Järvinen describes `8086:4fa0` / `8086:4fa1`
(upstream) and `8086:4fa4` (downstream) as "PCI switches integrated into
Intel Arc GPUs"; community `lspci` dumps show A770/A750 at `4fa0` and the
A380 at `4fa1`, always with `4fa4` downstream and the DG2 audio function on
a separate downstream port. Intel support article 000094587 states that the
card's internal node hierarchy always reports Gen1 x1 and that only the
bridge nearest the host shows the trained link, so the endpoint's Gen1 x1 is
a reporting quirk, not a downtrained link.

Measured on briefcase (2026-11-27, Sparkle A380, subsystem `172f:4194`):

| Node | Reported link |
|---|---|
| `00:01.0` CPU PEG root port | 16 GT/s x8 |
| `01:00.0` switch upstream (`4fa1`) | 16 GT/s x8 |
| `02:01.0` switch downstream (`4fa4`) | 2.5 GT/s x1 |
| `03:00.0` A380 | 2.5 GT/s x1 |

The host link is Gen4 x8, the A380's native width. Consequences:

- Do not treat the switch as a separate component, variable, or suspect.
- To check link width, read the CPU root port and the upstream port
  (`01:00.0` here); the endpoint and downstream ports always report
  Gen1 x1 on Arc cards.
- A genuinely stuck link would also show 2.5 GT/s x1 at the upstream port.
  That has not been observed on this machine.

Sources: [kernel patch](https://lore.kernel.org/all/20250918-xe-pci-rebar-2-v1-1-6c094702a074@intel.com/),
[Intel support article 000094587](https://www.intel.com/content/www/us/en/support/articles/000094587/graphics.html).

## Verification and recurrence

Check `/proc/cmdline`, available cpuidle states, PCIe power state, and the kernel
journal after activating a change. Test normal use and at least an overnight
locked/idle period. Earlier runs survived several days before another freeze,
so a 30-minute pass cannot establish a fix.

If it recurs, preserve the boot journal and record workload, uptime, display
state, and active parameters. Revisit firmware, memory, power delivery, and the
board; the original investigation did not include a completed memory test.

The [kernel module](../modules/nixos/base/kernel.nix) retains panic/watchdog
settings for detectable faults. Empty logs do not establish that the rest of
the hardware is healthy or that these detectors can observe every failure.

## Resolution (2026-10-26)

The platform was replaced: i3-10105F + MAXSUN MS-TZZ H410M → i5-13400TEF +
MAXSUN MS-Terminator B760M D4 (BIOS H7.8G). The board was retired, not
repaired — the 2026-08-03 and 2026-09-22 freezes both happened with every
mitigation active, and no root cause was confirmed.

Consequences in this repo:

- `intel_idle.max_cstate=1` and the `intel_oc_wdt` blacklist were removed
  from `hosts/briefcase/default.nix`.
- `pcie_port_pm=off` was removed from the Arc GPU profile.
- `RuntimeWatchdogSec=30s` is kept as a recovery-only net; iTCO_wdt was
  verified to own `watchdog0` on the new board.
- ASPM is disabled at every layer as a hard-freeze diagnostic (2026-10-31,
  after nine freezes): `pcie_aspm=off` in the Arc profile plus all BIOS ASPM
  options Disabled. This supersedes the 2026-10-26 configuration
  (`pcie_aspm.policy=powersave`) and its "consumer-desktop firmware does not
  program ASPM" rationale — the firmware was later found with every ASPM
  option Enabled, `_OSC` does not grant the OS the PCIe power-management
  control bit, and the r8169 driver manages RTL8125B ASPM outside the kernel
  policy scope.

## Recurrence on B760M (2026-11-01)

One silent freeze occurred with the platform in its current configuration:
the boot started 18:21:15, the journal stopped mid-write at 19:16:23 after
2h55m of uptime, and the machine was power-cycled at 19:18:22. The last entry
was a telemetry POST from a desktop application; no shutdown sequence
followed.

Recorded state:

| Item | Value |
|---|---|
| Kernel parameters | `pcie_aspm=off`, `i915.enable_guc=2` |
| BIOS ASPM | all options Disabled |
| Workload | Sunshine stream connected 18:21:54 and still connected; no local GPU inference (OCR ran on Colab) |
| GPU errors | none — no `GPU HANG`, no reset, no forcewake timeout for the whole boot |
| Fault messages | no panic, soft lockup, RCU stall, OOM, MCE, or EDAC |
| Memory pressure | earlyoom never crossed its threshold (last report at boot: 99.7% available) |

Two i915 engine wedges occurred earlier the same day (`rcs0` at 17:51:57 and
`vcs1` at 18:13:18) during concurrent Sunshine encode and OpenVINO inference.
Those logged `GPU HANG`, a heartbeat reset, and `Failed to reset chip`; they
are a different signature from this freeze.

The historical investigation recorded that every earlier freeze happened
during idle or shortly after screen lock, and that active sessions never
crashed. This freeze happened during an active Sunshine stream with
continuous desktop activity, so it does not match that pattern and may be the
i915 path above escalating into a kernel-level hang before i915 could log a
reset.

This was the first recorded recurrence after the 2026-10-31 `pcie_aspm=off`
change, so disabling ASPM at every layer did not prevent it. B760 provides no
ECC path and the platform exposes no EDAC interface, so DRAM errors would not
appear in the journal.

A second freeze followed 66 minutes later, on the corrected GPU parameters.
The boot started 19:21:08 with `i915.enable_guc=3` and `i915.enable_dc=0`
(log shows `GUC: submission enabled`, `SLPC enabled`, `RC enabled`), the
journal stopped mid-write at 20:27:03, and the machine was power-cycled; the
next boot started 20:35:26. A Sunshine stream had been connected since
19:22:29 and no local inference was running.

Diagnostics were again empty: no i915 error, no hung task (the 120 s detector
never fired), no hard lockup, no panic, and no iTCO watchdog reset despite a
30 s timeout. Enabling GuC submission and disabling display DC states did not
change the outcome, which is expected if these freezes are a separate failure
mode from the i915 engine wedges.

Reachability was tested during the wait before the power cycle and failed:
neither Tailscale nor ICMP got a reply for 120 s. The kernel itself stopped
rather than just the compositor, and the machine could not recover on its own
even though the iTCO watchdog was armed.

An overnight Memtest86+ run passed (owner report, 2026-11-01). Memtest
exercises DRAM in isolation; it does not cover load-dependent timing, power
delivery, or bus/DMA faults, so DRAM is deprioritised rather than eliminated.

Storage is deprioritised as well: the system disk was replaced before this
recurrence. The current root btrfs subvolume `@root` on `nvme1n1p2` (KIOXIA
EXCERIA G2 2 TB, firmware ECFA17.3) was created 2026-10-30 19:10, and the
19:16 freeze happened on that installation, so the old system disk cannot be
the common cause.

smartd reports `Self-Test Log error count increased from 0 to 1` for one NVMe
drive at every boot. An aborted self-test caused by an unclean reboot also
produces such an entry, so separating a real media failure from an artifact
of the freezes needed `smartctl -l selftest`. Resolved 2026-11-11: it is a
stale entry on the retired 1 TB disk — see
[Storage experiment (2026-11-11)](#storage-experiment-2026-11-11).

## Storage experiment (2026-11-11)

The boot started 2026-11-10 11:28:14. The journal stopped at 2026-11-11
02:40:06 and the forensics sampler fsynced its last row at 02:40:31, so the
machine died within two seconds of that sample. Uptime 15h12m. No stream had
been connected since 01:10:17, and the journal holds no panic, MCE, AER, NVMe
timeout, or btrfs error.

The sampler (`/var/log/freeze-sampler/last.log`; it survives a freeze and rotates
at 2 MiB) shows the machine was idle at the instant it stopped:

| Item | Value at 02:40:31 |
|---|---|
| load1 | 1.1 |
| C1 residency | ~95% of wall time (C2 and above are capped off) |
| CPU / GPU temperature | 43 °C / 44 °C |
| GPU clock | lowest DPM level, 300 MHz |
| NVMe temperatures | 49.9 °C / 62.9 °C |

The second drive had sat at 46.9 °C for the previous seven hours, then
reached 63.9 °C at 02:30:13 — two minutes after that boot's short self-test
started (02:28:22).

### The daily self-test window

smartd tests both NVMe drives once per day. All three early-morning freezes
in this series fall 12–40 minutes after that test:

| Freeze | Short self-test started | Interval |
|---|---|---|
| 2026-11-07 02:32:15 | 02:05:23 | 27 min |
| 2026-11-10 03:31:18 | 02:22:18 (complete reported 02:52:18) | 39 min |
| 2026-11-11 02:40:06 | 02:28:22 | 12 min |

The two freezes outside that window (2026-11-07 16:49:45 and 2026-11-08
21:36:33) had no self-test within hours, so the window does not explain
every incident on its own.

### The self-test log message is a stale entry

`smartctl -l selftest` on both drives, 2026-11-11:

| Drive | Log entries | Anomalies |
|---|---|---|
| 2 TB EXCERIA G2, S/N `84SA10FWKQJP` (`/`, `/home`, `/nix`, swap) | 13 | none |
| 1 TB EXCERIA, S/N `Y03A617IK2V2` (`/games`) | 20 | one `Completed: failed segments` |

The single anomaly is entry 15 on the 1 TB drive: segment 2, no failing LBA,
power-on hour 22926 — 344 power-on hours (about 15 daily tests) before the
newest entry, with every test since clean. smartd has no state directory
(`/var/lib/smartmontools` does not exist), so it re-derives that same stale
count at every boot and prints `increased from 0 to 1` again. It is not
evidence of a failure at freeze time.

Drive enumeration also swaps between boots: the 1 TB drive is `nvme1` in most
boots and `nvme0` in the 2026-11-07 11:33 and 16:52 boots. Identify drives by
serial number, not by `nvmeN`.

### PCIe topology

| Drive | Root port | ACPI path | Attachment |
|---|---|---|---|
| 2 TB EXCERIA G2 | `00:06.0` | `\_SB_.PC00.PEG0` | CPU-side M.2 |
| 1 TB EXCERIA | `00:1a.0` | `\_SB_.PC00.RP25` | PCH root port |

The same PCH owns the USB controllers (keyboard and mouse), the CNVi Wi-Fi
device, and the eSPI controller that hosts the iTCO watchdog. A root port
wedged in the PCH fabric therefore explains three long-standing symptoms at
once: dead USB input, a host unreachable over Tailscale and ICMP, and a
watchdog that sometimes never resets the board.

### The change

Single hardware change: the 1 TB `/games` disk is removed from its M.2 slot.
The volume is empty, so nothing is lost. Two deliberate non-changes:

- OneDrive is back on. Disabling it was a separate I/O hypothesis and is no
  longer one of the tested variables.
- smartd keeps its scheduled self-tests. The remaining 2 TB drive still gets
  one every day, which leaves a daily full-surface read alive as a control.

Config consequences: `/games` carries `nofail`, and `/games` is dropped from
`modules.capabilities.btrfs-scrub.fileSystems`, so the absent device cannot
delay the boot or fail a monthly timer.

| Outcome | Conclusion |
|---|---|
| Freezes stop | The 1 TB disk or PCH root port `00:1a.0` is implicated |
| Freezes continue in 02:00–03:00 | The daily read burst on the remaining drive, or the platform, is implicated; next single change is to stop the scheduled self-tests |
| Freezes move to other hours | Neither; return to the Wi-Fi and externally reachable service paths |

Rollback: put the disk back and add `"/games"` to the scrub list. Keeping
`nofail` is harmless either way.

## Mitigation parameters (as of 2026-11-01)

Every kernel parameter currently applied against the hard freeze, and the file
that sets it:

| Parameter | Set in | Purpose |
|---|---|---|
| `pcie_aspm=off` | Active GPU profile (`amd-polaris.nix`; retained in `intel-arc-a380.nix`) | Kernel ASPM subsystem off; BIOS ASPM is disabled by hand as well and does not appear in `/proc/cmdline` |
| `intel_idle.max_cstate=1` | `hosts/briefcase/default.nix` | Cap CPU idle at C1; `intel_idle` is the active driver, so this is the effective cap |
| `processor.max_cstate=1` | `hosts/briefcase/default.nix` | ACPI `processor` idle cap for the fallback path |
| `idle=nomwait` | `hosts/briefcase/default.nix` | Avoid MONITOR/MWAIT idle, the mechanism blamed in the July 2026 H410 diagnosis |
| `rcu_nocbs=0-15` | `hosts/briefcase/default.nix` | Offload RCU callbacks from all 16 CPUs |
| `iommu=off` | `hosts/briefcase/default.nix` | Disable DMA remapping. Renamed from the silently-ignored `iommu=disable` on 2026-11-08 — `disable` is not a valid value, so no IOMMU was ever configured from this entry either way |
| `pcie_port_pm=off` | `hosts/briefcase/default.nix` | Disable runtime PM on PCIe ports (2026-11-12). `00:06.0` (CPU-side M.2) still reported `power/control=auto` after `pcie_aspm=off`, so this closes the last port-level channel. Caveat: both root ports showed `runtime_suspended_time = 0` for the whole boot, so they were never autosuspending and the parameter is expected to be inert here; it is `__setup()`-style (`pcie_port_pm_setup` in `/proc/kallsyms`), not a `/sys/module` parameter |
| `i915.enable_guc=3` | `hosts/briefcase/gpu/intel-arc-a380.nix` | GuC submission + HuC; also enables SLPC and context-level reset |
| `i915.enable_dc=0` | `hosts/briefcase/gpu/intel-arc-a380.nix` | Keep the display out of DC3/5/6 |
| `i915.disable_power_well=0` | `hosts/briefcase/gpu/intel-arc-a380.nix` | Keep display power wells powered |
| `i915.enable_sagv=0` | `hosts/briefcase/gpu/intel-arc-a380.nix` | Disable SAGV |

The `i915.*` entries only exist on Arc hosts. The AMD Polaris profile carries
only `pcie_aspm=off`; the `intel_idle`, `processor`, `idle`, `rcu_nocbs` and
`iommu` entries live in the host module and survive a GPU swap.

Why they were stacked: the freeze is intermittent (roughly hourly under load,
one or two per day otherwise), so a stable run has to last several multiples
of that interval before it means anything. The set was applied together to
reach a stable machine quickly. If the freezes stop, remove entries one at a
time to attribute the effect; a reversal test (remove the whole set and watch
for a return within a few hours) is the strongest single check.

2026-12-01: this entire set was removed for the stock-kernel run — the host
`boot.kernelParams` string was deleted, and the i915 workarounds plus
`pcie_aspm=off` were deleted from the GPU profile. The table above is kept as
the historical record; the current cmdline carries none of it.

## Reusing the H410 + i3-10105F hardware

If the retired board and CPU are pressed into service elsewhere, apply all
of the following — each line was load-bearing on that platform:

```nix
# hosts/<host>/default.nix
boot.kernelParams = [ "intel_idle.max_cstate=1" ];   # C2/C3 drops the PCIe link
boot.blacklistedKernelModules = [ "intel_oc_wdt" ];  # iTCO_wdt must win watchdog0
systemd.settings.Manager.RuntimeWatchdogSec = "30s"; # recovery-only net

# GPU profile (any discrete GPU)
boot.kernelParams = [ "pcie_port_pm=off" ];          # port runtime PM drops the link
```

Do **not** enable `pcie_aspm.policy=powersave` on that board — forced ASPM
was removed 2026-08-03 during the freeze investigation and only ~1 W was at
stake. Caveats: the mitigations reduced but never eliminated the freeze
rate (two incidents happened with all of them active), and a completed
memory test was never run on that platform.

## 2026-11 B760M freeze series and the forensic instrumentation (2026-11-12 .. 11-26)

The freeze continued on the B760M after the 2026-10-26 platform swap,
through three GPU generations (NVIDIA → Arc A380 → WX 5100), two streaming
stacks (Sunshine → hermes wlr capture), one drive removal, the iommu
correction, and every software mitigation above. This section supersedes
the earlier notes for the current platform.

### Ledger — abrupt logless terminations (sampler-pinned to ≤2 s unless noted)

| Death (CST) | Uptime | Last activity before death | Class |
|---|---|---|---|
| 11-12 08:15:41 | 21 min | session teardown | other |
| 11-14 18:18:01 | 2 d 10 h | koishi retry loop (ruled noise) | other |
| 11-17 20:08:52 | 2 d 5 h | stream client_quit +43 s | teardown? |
| 11-20 03:32:12 | 2 d 5 h | inside smartd window | smartd? |
| 11-20 11:58:33 | 1.5 h | AI-agent load | other |
| 11-20 14:11:36 | 1.2 h | onedrive sync complete | other |
| 11-21 15:03:16 | 1 d 20 m | onedrive sync complete | other |
| 11-21 16:57:01 | 14 min | stream teardown +11 min | teardown? |
| 11-21 19:35:21 | 14 min | gh API timeouts | other |
| 11-22 16:58:04 | 2 h 10 m | hermes pad-probe flood | teardown? |
| 11-23 08:00:08 | 4 h 42 m | logrotate +5 s (hourly job — coincidence) | other |
| 11-24 02:26:58 | 13 h 39 m | smartd short self-test **in progress** | smartd? |
| 11-24 22:02:02 | 10 h 43 m | GPU active, koishi flood | other |
| 11-25 00:30:21 | 102 s | greet freeze; stream teardown +46 s | teardown? |
| 11-25 08:40:50 | 6 h 37 m | idle (load 0.2, GPU 426 MHz) | other |
| 11-26 10:02:45 | 24 h | unclear — freeze or maintenance cut | — |
| 11-26 13:43:08 | 1 h 5 m | idle after heavy-load hour (smartd paused) | other |

Every one: journal ends mid-activity with zero kernel-side warnings, no
panic, no OOM, no MCE/EDAC, no AER, iTCO watchdog (30 s, armed) silent,
kernel.panic_on_oops / hardlockup_panic / softlockup_panic /
hung_task_panic (30 s) — armed since the H410 era — never fired. Deaths
occur cold-idle (load 0.05–0.3, GPU 300 MHz, CPU ~40 °C) and under load
(up to 18) alike.

2026-12-01: the panic sysctls above were removed from
`modules/nixos/base/kernel.nix` as part of the stock-kernel direction; they
never produced a pstore entry. The sampler, netconsole and iTCO remain as the
freeze forensics/recovery.

### Trigger correlates (neither sufficient)

- **smartd window**: all four overnight deaths landed in the 02:00–03:30
  window, the last one mid-self-test. Scheduled self-tests were paused
  2026-11-24 (`modules/nixos/capabilities/smart.nix`, attribute monitoring
  kept); the first paused nights (11-25, 11-26) both survived the window.
- **stream teardown**: 4 of 14 deaths within ≤11 min of a hermes
  `client_quit` vs ~3 % chance for random placement (~10× enrichment).
  Not sufficient: an 11-16 night saw five teardowns plus a self-test with
  no death. Kernel-level companion detail: hermes' libvirtualhid virtual
  pads (playstation/nintendo) fail probe repeatedly (-5/-19/-110).
- Ruled out as signals by base-rate checks: logrotate (hourly), koishi
  ECONNREFUSED to 124.221.151.72 (thousands of lines, remote-side),
  loglevel-filtered kernel quiet.

### Instrumentation built and verified, then removed 2026-11-26 (netconsole replaces it)

**Removed 2026-11-26, ~13:00.** The reset line is unresponsive in the
frozen state (two observations), so every recovery was necessarily a cold
power-off, which wipes the RAM region before it is ever read — the console
camera could not deliver in practice. netconsole (UDP to an ESP32
receiver) replaces it: the log leaves the machine at printk time and
survives any recovery method. The built-in efi_pstore resumes as the
panic-dump fallback automatically (its July, October and November archives
are still in `/var/lib/systemd/pstore/`). The verification story below is
kept for the record.

1. **ramoops 12 MiB**, top of `hosts/briefcase/default.nix` kernelParams:
   `reserve_mem=12M:4096:ramoops_mem`, `ramoops.mem_name=ramoops_mem`,
   `ramoops.console_size=262144`, `ramoops.record_size=262144`,
   `pstore.backend=ramoops`, `boot.kernelModules = [ "ramoops" ]`.
   Three stock-kernel traps hit on the way: no boolean `console` module
   parameter exists (a positive `console_size` is the switch); module
   params go through kstrtoul so "256K" suffixes are rejected (plain
   byte counts only); and `pstore.backend=ramoops` is mandatory because
   the built-in efi_pstore claims the single pstore backend slot first.
2. **Kernel override** in `hosts/briefcase/default.nix`:
   `structuredExtraConfig.PSTORE_CONSOLE = yes` via
   `linuxPackages_latest.extend`. The stock kernel builds
   `CONFIG_PSTORE_CONSOLE=n`, so the pstore console — every warn+ printk
   streamed into the region as it happens — does not exist regardless of
   parameters. Verified live: `printk: legacy console [ramoops-1] enabled`.
3. **Recovery protocol**: after a freeze, press the case reset button
   (wired to JFP1) — a warm reset preserves the RAM region. Never hold
   power: a cold power-off wipes the region and the evidence. After the
   reboot systemd-pstore archives the record to
   `/var/lib/systemd/pstore/console-ramoops-0` (root-readable). Verified
   2026-11-26 17:47: a KERN_ERR marker injected at uptime 540 s survived
   the warm reset and landed in the archive (2253 bytes), content
   confirmed by grep.
4. **freeze-sampler per-boot archives** (`hosts/briefcase/freeze-sampler.nix`):
   the sampler renames each finished boot's log to
   `/var/log/freeze-sampler/boot-YYYYmmdd-HHMMSS.log` (keeps 5) instead of
   letting the 2 MiB rotation overwrite history; death-moment rows are
   pinned to ≤2 s. Since 2026-11-27 the rows also carry journald's
   scheduler state and wchan, `nvme1` write/discard counters, total btrfs
   discardable bytes, and the default route's NIC error/drop/carrier
   counters — the last ~70 s of the two most recent deaths had zero
   journald lines while this sampler kept fsyncing, so the extension
   targets that window. The unit and log directory were renamed from
   `gpu-watch` when the sampler stopped being GPU-only.

### netconsole + ESP32 watchdog deployed (2026-11-26, evening)

Replacement for the removed pstore line. Hardware: ESP32-C3 SuperMini on
an always-on USB charger, static IP 192.168.0.90 (inside the router's
reserved <100 range, outside the DHCP pool; also answers to
`briefcase-watchdog.local` via mDNS), firmware in
`~/dev/briefcase-watchdog` (PlatformIO + Arduino). PC side:
`hosts/briefcase/watchdog-pc.nix`.

1. **netconsole**: modern kernels removed the boot parameter — this one
   ignores it silently — so the target is configured via configfs by the
   `netconsole-setup.service` oneshot in `hosts/briefcase/watchdog-pc.nix`:
   dev_name=enp5s0, remote_ip=192.168.0.90, remote_port=6666. dev_name-only
   binds to the NIC's current address, so a DHCP lease change on the PC
   does not break it. Verified end to end 2026-11-26 ~23:20: a KERN_ERR
   marker written to /dev/kmsg landed in the ESP32's log at
   `http://192.168.0.90/log`. Deployment gotchas, all three hit live: the
   setup script must not call modprobe (kmod is not in the unit's PATH —
   load the module via `boot.kernelModules`); systemd's stock
   sys-kernel-config.mount skips itself whenever the configfs module is
   already loaded, so the service mounts configfs itself instead of a
   fileSystems entry; and a netconsole target that persisted across a
   configfs unmount/remount stays enabled, and enabled targets reject
   attribute writes — the script writes `enabled=0` before the attributes.
   Gotcha: a marker written immediately after target enable is lost while
   the netpoll neighbour entry is still resolving — steady-state delivery
   is unaffected.
   plus `boot.kernelModules = [ "netconsole" ]` (the kernel keeps the
   cmdline param and applies it when the module registers). Every console
   printk line lands in the ESP32's LittleFS ring buffer (~192 KB) in real
   time — immune to freeze, reset and power cut.
2. **consoleLogLevel 7** (was the default 4): info-level breadcrumbs now
   reach the console and therefore netconsole. Set via
   `boot.consoleLogLevel`, not a raw `loglevel=` kernelParam — NixOS
   appends its own `loglevel=` near the end of the cmdline and a duplicate
   raw param loses to it (last occurrence wins).
3. **heartbeat**: `briefcase-heartbeat.service` sends a UDP
   `HB seq=… up=…s` packet to :6666 every 30 s. The firmware disarms on
   `BYE`, which `ExecStop` sends when the service stops inside every
   shutdown/reboot cascade — a clean shutdown is never mistaken for a
   freeze.
4. **ESP32 watchdog logic**: heartbeat silent >180 s while the PWR_LED
   classifies "on" → PWR_BTN optocoupler long-press sequence (5 s hold =
   hard off, 2 s gap, 0.2 s tap = power on). The reset line is not used
   for recovery (measured dead in the frozen state twice). Web console at
   `http://192.168.0.90` or `http://briefcase-watchdog.local` (status, log,
   arm/disarm, remote pulses).

Unwired-first deployment: the optocoupler outputs and button/LED inputs
are not connected yet; netconsole receiving works immediately, recovery
activates when the wiring lands. A manual power cycle is the interim
recovery (netconsole evidence survives it by design).

### Freeze 2026-11-27 00:51:42 (first with the full camera chain live)

Freeze #18. The 21:18 boot died at 00:51:42 after 3.5 h; user power-cycled
at ~00:52:01 and the machine was back at 00:53:28. Findings:

- Same silent signature at loglevel 7: the kernel printed nothing in its
  final hour; journal's last line is a routine Hermes health check.
- **Sampler outlived journald by 19 s** (freeze-sampler rows continue to
  00:52:01, readings nominal: load 0.6, CPU 46 °C, GPU idle 300 MHz).
  Matches freeze #16 (37 s). Working theory: the freeze takes out
  logging/block paths first while parts of userspace keep running.
- The ESP32 netconsole ring held the previous boot's last console lines
  AND the fresh boot's early lines across the user's power cut — the
  camera survives recovery power cuts by design. (The board itself lost
  power during the cut — it was still on host USB then; it has since
  moved to an independent charger.)
- The watchdog did not fire: total downtime (2 m 46 s) was below the
  180 s heartbeat threshold. Correct per design — short freezes are the
  user's domain (they beat the watchdog by walking over), long ones are
  its domain.
- Side-quest: the same power cut corrupted six half-written nix store
  paths from an interrupted build; repaired per procedure (verify →
  delete empty .drv per nix#11148 → verify → rebuild, see
  briefcase-watchdog PLAN.md for the full chain).

### Open items

- End-to-end netconsole verification pending: after the next `nhs`, send
  a `logger` line and confirm it appears at
  `http://192.168.0.90/log`; during the next freeze, harvest the ESP32
  tail instead of relying on the journal.
- Memory pairing done 2026-11-26 (two CMK16GX4M2A2400C14, mixed sticks
  removed); freeze behaviour on the paired set is being observed. Four
  freezes on the evening of 2026-11-26 (20:42, 21:08, 21:15, worst
  spacing 7 min) before the watchdog went live.
- BIOS settings photos still outstanding (effects-side readout done:
  C-states capped at C1, PL1=220 W/PL2=253 W against a 65 W-class CPU,
  Above-4G on, Secure Boot off, GPU link Gen3 x16 ASPM disabled; AC Power
  Loss = Power On confirmed from the MAXSUN_OCSETUP variable). Board:
  Maxsun MS-Terminator B760M D4, BIOS H7.8G (2025-06-29), CPU string
  "i5-13400TEF" (OEM-suffix variant).
- Optocoupler wiring (GPIO5→JFP1 PWR_BTN, GPIO4→RESET, GPIO6/7 case
  buttons, GPIO20 PWR_LED) to land when the connectors arrive.
