# zellij is not desktop-specific: every TUI host gets the same attach-or-create
# `main` behavior. Desktop hosts receive this module through
# home/desktop.nix -> home/tui.nix.
{ ... }:

{
  programs.zellij = {
    enable = true;
    settings = {
      keybindings = "normal";
      theme = "catppuccin-macchiato";
      show_startup_tips = false;
      on_force_close = "quit";
      # Manual screen-like slot: bare `zellij` re-enters the single named
      # session (attach-or-create) instead of spawning randomly-named ones.
      session_name = "main";
      attach_to_session = true;
    };
  };
}
