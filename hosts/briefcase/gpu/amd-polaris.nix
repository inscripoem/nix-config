{ config, lib, pkgs, ... }:

# GPU profile: AMD Polaris 10 (Radeon Pro WX 5100, PCI ID 0x67c7).
#
# The WX 5100 is a GCN 4 card driven by the in-tree amdgpu driver. Keep the
# display stack on Mesa's modesetting path and expose the radeonsi VA-API
# backend to both the desktop and the Hermes streaming services.
#
# Do not pin a connector here. The four DisplayPort connectors are enumerated
# by the kernel and can change order when a monitor or dummy plug moves; the
# display and Hermes configuration therefore discovers the active output
# at runtime.
{
  hardware.graphics.enable = true;

  services.xserver.videoDrivers = [ "modesetting" ];
  boot.initrd.kernelModules = [ "amdgpu" ];

  # Keep the ASPM mitigation used by the hard-freeze experiment. The Intel
  # i915-only parameters live in the retained Arc profile and disappear when
  # that profile is not imported.
  boot.kernelParams = [
    "pcie_aspm=off"
  ];

  environment.sessionVariables.LIBVA_DRIVER_NAME = "radeonsi";

  # Explicit service environments cover the root greeter, which does not
  # inherit the graphical user's session variables. The greeter service only
  # exists while auto-login is off (see capabilities/hermes.nix), so the
  # environment must be defined conditionally — an unconditional
  # `systemd.services.hermes-greeter.…` path would recreate an ExecStart-less
  # unit stub under auto-login.
  systemd.services = lib.mkIf (!config.services.displayManager.autoLogin.enable) {
    hermes-greeter.environment.LIBVA_DRIVER_NAME = "radeonsi";
  };
  systemd.user.services.hermes.environment.LIBVA_DRIVER_NAME = "radeonsi";

  environment.systemPackages = with pkgs; [
    libva-utils
    nvtopPackages.amd
    radeontop
  ];

  # Stable render-node path of this card. Compositors that pin their primary
  # device (niri's render-drm-device) need it whenever a virtual-display
  # driver (hermes-kms, card0) is loaded alongside: without the pin the
  # virtual card wins Smithay's primary_gpu rule and nothing can render.
  options.modules.hardware.primaryRenderDevice = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    description = "Render node path of the active GPU profile's card.";
  };
  config.modules.hardware.primaryRenderDevice =
    "/dev/dri/by-path/pci-0000:01:00.0-render";
}
