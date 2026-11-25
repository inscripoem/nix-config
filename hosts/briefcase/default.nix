{ pkgs, ... }:

{
  imports = [
    ./hardware-configuration.nix
    ./disk-config.nix
    # Active GPU profile. Swap this line — and only this line — when the
    # card changes. Old profiles in ./gpu/ stay around for swap-back.
    ./gpu/amd-polaris.nix
    ./gpu/watch.nix
  ];

  # Bootloader configuration for Briefcase (UEFI)
  # Assumes UEFI system as disk-config.nix defines an ESP partition
  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  # Feed the PCH iTCO watchdog (heartbeat=30s) so a whole-machine hang
  # auto-resets instead of waiting for a manual power cycle. RuntimeWatchdogSec
  # makes systemd ping it every 15s; keep this below the 30s hardware timeout.
  # Kept from the H410 era (docs/hard-hang-cstate.md) as a recovery-only net
  # while the B760M platform is on observation; verified on this board that
  # iTCO_wdt owns /sys/class/watchdog/watchdog0.
  systemd.settings.Manager.RuntimeWatchdogSec = "30s";

  # Silent hard-freeze isolation (2026-11-01). Community reports of the same
  # logless freeze (journal cut mid-write, no panic, watchdog not firing) list
  # these: keep the CPU in C1, stop using MWAIT, offload RCU callbacks, and
  # disable DMA remapping. intel_idle is the active driver on this CPU, so the
  # intel_idle cap is the one that takes effect; the processor cap covers the
  # ACPI fallback. Remove entries one at a time to attribute a fix. Costs idle
  # power and drops IOMMU isolation.
  boot.kernelParams = [
    "intel_idle.max_cstate=1"
    "processor.max_cstate=1"
    "idle=nomwait"
    "rcu_nocbs=0-15"
    "iommu=off"
    # Last PCIe power path, closed for completeness (2026-11-12). Runtime PM
    # of a port is a separate channel from ASPM and survives pcie_aspm=off,
    # so 00:06.0 (CPU-side M.2, ACPI PEG0) still reported power/control=auto.
    # Measured caveat: runtime_suspended_time stayed 0 for the whole boot on
    # both root ports, so they never actually entered runtime suspend and
    # this parameter is expected to be inert on this board. It costs nothing
    # and pins the ports in D0 if a future arm starts autosuspending them.
    # The switch is an __setup() parameter, not a module parameter, so look
    # for it in /proc/kallsyms (pcie_port_pm_setup), not /sys/module.
    # See docs/hard-hang-cstate.md.
    "pcie_port_pm=off"
    # Freeze forensics (2026-11-24, params corrected 2026-11-25): pstore in
    # RAM. reserve_mem carves a named 12 MiB region; the ramoops module
    # (boot.kernelModules below) claims it by name at load. console_size>0
    # arms the pstore console, which lands every printk in the region as
    # it arrives — the closest thing to netconsole that needs no second
    # machine — and record_size keeps panic/oops dumps working. Sizes are
    # plain bytes: module params go through kstrtoul and reject "256K"
    # suffixes, and there is no boolean console parameter (the first
    # attempt failed with "unknown parameter 'console'" + Invalid
    # argument). No freeze so far has produced a panic signature, so an
    # empty pstore after a freeze is itself evidence. Records do not
    # survive a cold power-off — after a freeze, press the case reset
    # button instead of holding power so the region stays intact. See
    # docs/hard-hang-cstate.md.
    "reserve_mem=12M:4096:ramoops_mem"
    "ramoops.mem_name=ramoops_mem"
    "ramoops.console_size=262144"
    "ramoops.record_size=262144"
    # The pstore core allows a single registered backend, and the built-in
    # efi_pstore claims it before the ramoops module ever loads ("backend
    # 'efi_pstore' already in use: ignoring 'ramoops'"). This tells the
    # core to accept only ramoops and let the EFI one pass. See
    # docs/hard-hang-cstate.md.
    "pstore.backend=ramoops"
  ];
  boot.kernelModules = [ "ramoops" ];

  networking.hostName = "briefcase";

  # Palworld dedicated server — game port (UDP only; RCON/REST API would
  # need extra TCP ports but are disabled by default).
  networking.firewall.allowedUDPPorts = [ 8211 ];

  # magpie gateway LAN sharing (app: home/packs/ai/magpie.nix). The tray
  # process already binds *:3425 with magpie's own lan=true; non-loopback
  # callers must present a gateway key (magpie gateway-key), so this only
  # exposes the auth gate. Unconditional like the class-wide LocalSend
  # opening in modules/nixos/desktop/display-managers.nix.
  networking.firewall.allowedTCPPorts = [ 3425 ];

  # Pull in linux-firmware so Intel AX210 (and friends) get iwlwifi-*.ucode.
  # Without this the PCIe Wi-Fi half of the card fails to probe even though
  # USB-side Bluetooth keeps working with in-tree btusb.
  hardware.enableRedistributableFirmware = true;

  # SayoDevice CM6K foot pedal (8089:000c): user-space consumers open
  # its nodes directly — Python evdev workers read the event nodes
  # (no logind TakeDevice path like the compositor), and the vendor web
  # configurator (WebUSB/WebHID) opens the usb/hidraw nodes. uaccess
  # grants the active seat user only; the serial pins the grant to this
  # one unit. Numbered <70 so the tag is set before 73-seat-late.rules,
  # which invokes the uaccess builtin.
  services.udev.packages = [
    (pkgs.writeTextDir "lib/udev/rules.d/70-cm6k-pedal.rules" ''
      SUBSYSTEM=="input", KERNEL=="event*", ATTRS{idVendor}=="8089", ATTRS{idProduct}=="000c", ATTRS{serial}=="03CDABF106D3BD9170FFFFFFFF0300", TAG+="uaccess"
      SUBSYSTEM=="hidraw", ATTRS{idVendor}=="8089", ATTRS{idProduct}=="000c", ATTRS{serial}=="03CDABF106D3BD9170FFFFFFFF0300", TAG+="uaccess"
      SUBSYSTEM=="usb", ATTRS{idVendor}=="8089", ATTRS{idProduct}=="000c", ATTRS{serial}=="03CDABF106D3BD9170FFFFFFFF0300", TAG+="uaccess"
    '')
  ];

  # Enable Tailscale client-side routing tweaks (rp_filter = loose).
  # Required for using a peer as exit node or accepting subnet routes
  # advertised by other tailnet nodes. The tailscale capability enables
  # the base daemon; this host opts into routing features.
  services.tailscale.useRoutingFeatures = "client";
}
