{
  # Shared secret-service backend name for Electron/Chromium apps.
  # Electron's keytar/os_crypt checks XDG_CURRENT_DESKTOP to decide whether
  # to initialize a keyring backend — unknown DEs (e.g. "niri") get skipped
  # entirely, regardless of whether org.freedesktop.secrets is available on
  # DBus. Passing --password-store=<backend> bypasses that detection and
  # calls libsecret directly. Consumed by desktop/browsers.nix,
  # desktop/editors-gui.nix, packs/ai/workbuddy.nix, packs/ai/orca.nix,
  # and packs/remote.nix.
  # System-level keyring infrastructure: modules/nixos/desktop/keyring.nix.
  # Defined here rather than in the desktop group: packs are imported
  # centrally into every NixOS host's HM via sharedModules in
  # lib/nixosModules.nix, so any host enabling a pack that consumes this
  # module arg resolves it — defining it only in the desktop group would
  # fail with an attribute-missing error on non-desktop hosts.
  _module.args.passwordStore = "gnome-libsecret";

  imports = [
    ./ai
    ./creative.nix
    ./gaming.nix
    ./headless-keyring.nix
    ./office.nix
    ./onedrive.nix
    ./remote.nix
    ./ssh-identity.nix
    ./toolchain.nix
  ];
}
