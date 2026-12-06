# Linux build of orca from the llm-agents input, with optional close-to-tray
# and silent-start patches, an ORCA_SILENT_START wrapper twin of bin/orca-ide
# for XDG autostart, the matching autostart desktop template, and a
# Wayland IME flag wrapper of bin/orca-ide (fcitx5-vinput#464).
#
# The bin/orca-ide wrapper also prefixes glib and libsecret onto PATH:
# Orca's main process shells out to gdbus for the Linux Secret Service
# (Antigravity account switching) and to secret-tool for Cursor logins.
# Both are looked up on PATH, not linked, so a missing binary surfaces as
# "keyring unavailable" instead of a load error.
#
# It also passes --password-store from the shared passwordStore module arg
# (home/packs/default.nix). Chromium only auto-selects gnome-libsecret on
# GNOME/KDE-like desktops, so on niri it would otherwise fall back to
# basic_text even with an unlocked keyring.
#
# The optional desktop asar edits live in ./orca-patch.py: five semantic
# patches whose regex anchors
# wildcard the minified identifiers, so routine per-release identifier
# reshuffles don't break the build; a genuine upstream refactor of one of
# the five sites still fails the build loudly (context dump). The archive
# is re-laid out after patching, so replacements may change length.
#
# This is a function over the upstream derivation, not a package of its
# own: the flake wiring (which orca to feed in) lives in home/packs/ai/orca.nix
# and version bumps ride llm-agents flake updates, so there is no
# update-versions.sh section (same exemption class as the workbuddy
# autostart twin).
{
  orca,
  python3,
  stdenv,
  lib,
  glib,
  libsecret,
  passwordStore,
  enableDesktopPatch ? true,
}:
if !stdenv.hostPlatform.isLinux then
  orca
else
  orca.overrideAttrs (old: {
    nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ python3 ];
    postInstall = (old.postInstall or "") + ''
      ${lib.optionalString enableDesktopPatch ''
        python3 ${./orca-patch.py} $out/lib/Orca/resources/app.asar
      ''}

      # Autostart twin of bin/orca-ide: identical entry point plus the
      # ORCA_SILENT_START env gate consumed by the asar patch above
      # (boots to tray only; manual launches keep showing the window).
      echo '#!/bin/sh' > $out/bin/orca-autostart
      echo 'export ORCA_SILENT_START=1' >> $out/bin/orca-autostart
      echo "exec $out/bin/orca-ide \"\$@\"" >> $out/bin/orca-autostart
      chmod +x $out/bin/orca-autostart
    '';
    # The autostart desktop template needs the shipped entry, which
    # copyDesktopItems only drops after postInstall — chain postFixup
    # (keeping upstream's autoPatchelf) and generate it there.
    postFixup = (old.postFixup or "") + ''
      mkdir -p $out/share/orca
      sed "s|Exec=.*|Exec=$out/bin/orca-autostart %U|" \
        $out/share/applications/orca-ide.desktop \
        > $out/share/orca/orca-autostart.desktop

      # Wayland IME flags for the embedded xterm.js terminal, replicated
      # verbatim from the fcitx5-vinput#464 maintainer recipe and verified
      # on niri 2026-10-30: with these flags, stock vinput dictation (bare
      # commit_string) lands. The ozone pair is likely a no-op (orca is
      # already a native Wayland client) but is kept for fidelity with the
      # tested configuration. Wrapper interception, not a desktop-file edit,
      # so every caller — launcher entry, the orca-autostart twin, tray
      # relaunch — inherits the PATH prefix and the flags; a missing
      # upstream bin/orca-ide fails the build loudly.
      mv $out/bin/orca-ide $out/bin/.orca-ide-real
      {
        echo '#!/bin/sh'
        echo 'export PATH=${lib.makeBinPath [ glib libsecret ]}:$PATH'
        echo 'export ORCA_IDE_OZONE_PLATFORM=wayland'
        echo "exec $out/bin/.orca-ide-real --password-store=${passwordStore} --enable-features=UseOzonePlatform --ozone-platform=wayland --enable-wayland-ime --wayland-text-input-version=3 \"\$@\""
      } > $out/bin/orca-ide
      chmod +x $out/bin/orca-ide
    '';
  })
