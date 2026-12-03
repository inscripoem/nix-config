{ pkgs, ... }:
{
  # Pin the LTS branch explicitly instead of trusting pkgs.linuxPackages.
  # "Default in nixpkgs" is not the same promise as "longterm on kernel.org":
  # when nixpkgs promotes a new default the branch would drift silently, and a
  # server class is exactly where that drift is least welcome. Naming the
  # branch makes the next promotion a loud eval failure instead.
  # Plain assignment outranks the base module's mkDefault (linuxPackages_latest);
  # a specific host can still mkForce a different kernel.
  boot.kernelPackages = pkgs.linuxPackages_6_18;

  # Less aggressive panic timeout than the desktop base default.
  # Server uptime matters more than crash forensics.
  boot.kernel.sysctl = {
    "kernel.panic" = 60;
  };
}
