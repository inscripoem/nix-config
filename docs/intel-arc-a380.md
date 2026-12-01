# Intel Arc A380 on briefcase

[The Arc profile](../hosts/briefcase/gpu/intel-arc-a380.nix) configures the
DG2/Alchemist A380 (`0x56a5`) and is the active GPU profile on briefcase. The
AMD Polaris profile is retained for swap-back; see
[AMD Polaris](amd-polaris.md).

## Configuration decisions

| Setting | Purpose |
|---|---|
| Xorg `modesetting` driver | Mesa-based X11 fallback; the active session is niri/Wayland |
| `i915` in initrd | Early kernel graphics initialization |
| `intel-media-driver`, `LIBVA_DRIVER_NAME=iHD` | VA-API decode/encode |
| `vpl-gpu-rt` | oneVPL media runtime |
| `intel-compute-runtime` | OpenCL and Level Zero |
| `hardware.intel-gpu-tools.enable` | GPU monitoring integration |

The i915/PCIe power-management workarounds (`i915.enable_guc=3`,
`i915.enable_dc=0`, `i915.disable_power_well=0`, `i915.enable_sagv=0`,
`pcie_aspm=off`) were removed on 2026-12-01 for the stock-kernel run; the
host-level mitigation params were removed in the same pass. See
[hard-hang-cstate.md](hard-hang-cstate.md) for the freeze history and the
current test state.

The host enables redistributable firmware. The profile installs
`nvtopPackages.intel`. Recheck kernel support and actual initialization logs
before re-adding GuC/HuC or PCIe power settings.

See [idle hangs](hard-hang-cstate.md) and
[power observations](intel-arc-a380-power.md) for platform limitations.

## Verification

```sh
vainfo
journalctl -b -k | rg -i 'i915|xe|GuC|HuC|drm'
intel_gpu_top
```

Inspect reported VA-API profiles and initialization errors. Exercise actual
video playback or streaming encoding while monitoring the GPU; library presence
alone does not prove hardware acceleration is in use.

## Display backend

The active session is niri (Wayland) with DMS. The pre-login Sunshine/hermes
capture was retired when `prelogin` and `virtualDisplay` were disabled on
2026-11-29; the dual-service greeter/user handoff is the current path. Older
SDDM/Plasma X11 notes no longer apply.
