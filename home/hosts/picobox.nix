# Headless entry point: core plus the TUI group only. No desktop group, so
# plasma-manager, niri, browser and editor-GUI modules stay out of the closure.
{ ... }:

{
  imports = [ ../tui.nix ];

  packs.toolchain.enable = true;
}
