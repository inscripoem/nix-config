{
  lib,
  stdenv,
  fetchurl,
  patchelf,
  wrapGAppsHook3,
  glib,
  gtk3,
  gdk-pixbuf,
  pango,
  cairo,
  atk,
  webkitgtk_4_1,
  libsoup_3,
  wayland,
  libx11,
  fontconfig,
}:

let
  version = "0.1.6109";

  # Upstream ships two independent Linux artifacts per release, and they are
  # not two entry points into one build:
  #
  #   magpie-linux-<arch>      GUI build, dynamically linked against GTK 3 +
  #                            WebKitGTK 4.1. Carries the full CLI surface too.
  #   magpie-cli-linux-<arch>  terminal build, no GTK/WebKit linkage at all.
  #
  # Both are installed here, into separate outputs, so a host picks one
  # without dragging the other's dependencies into its closure: the default
  # `out` is the GUI build, `cli` is the terminal build (verified 2026-12-04:
  # `nix-store -q --references` on the cli output is empty and the binary runs
  # standalone). Building either output realises both, so pinning the CLI on a
  # headless host still downloads WebKit once at build time — after that only
  # the 94 MiB cli output stays reachable.
  #
  # The terminal build hides the GUI subcommands (`magpie tray` answers "this
  # build has no GUI"), and neither build has a `serve` subcommand: the
  # headless entry point is `magpie web --no-open --gateway`.
  src =
    {
      "x86_64-linux" = fetchurl {
        url = "https://github.com/yetone/magpie-releases/releases/download/v${version}/magpie-linux-amd64";
        hash = "sha256-2LJjtj1q/gw8wKjLqAH2jbVXweKAoMLv4Kk60BTuZqc=";
      };
      "aarch64-linux" = fetchurl {
        url = "https://github.com/yetone/magpie-releases/releases/download/v${version}/magpie-linux-arm64";
        hash = "sha256-3tKuXZ0u8KyMds/JX8VXWUdV7lCucWD26Abs/ZHFS/c=";
      };
    }
    .${stdenv.hostPlatform.system} or (throw "magpie: unsupported system ${stdenv.hostPlatform.system}");

  srcCli =
    {
      "x86_64-linux" = fetchurl {
        url = "https://github.com/yetone/magpie-releases/releases/download/v${version}/magpie-cli-linux-amd64";
        hash = "sha256-7NTSZpu2YObpCxRNxZ0mEspS1xH2olWu0/MMcGlfMas=";
      };
      "aarch64-linux" = fetchurl {
        url = "https://github.com/yetone/magpie-releases/releases/download/v${version}/magpie-cli-linux-arm64";
        hash = "sha256-zqvqfcaKgpDiYjkT2hJvP7MBtctglXNyXu/tDEjIygE=";
      };
    }
    .${stdenv.hostPlatform.system} or (throw "magpie: unsupported system ${stdenv.hostPlatform.system}");

  # Same icon upstream's install.sh drops into the hicolor theme.
  icon = fetchurl {
    url = "https://usemagpie.ai/img/icon-256.png";
    hash = "sha256-V0N8ZZbgWo/PxC1CiMAwqgDthraf411GTWnXAmFQxwQ=";
  };

  libs = [
    glib
    gtk3
    gdk-pixbuf
    pango
    cairo
    atk
    webkitgtk_4_1
    libsoup_3
    wayland
    libx11
    fontconfig
  ];
in
stdenv.mkDerivation {
  pname = "magpie";
  inherit version;

  inherit src srcCli;

  # Default `out` keeps the GUI build; `cli` carries the terminal build only.
  outputs = [
    "out"
    "cli"
  ];

  # RUNPATH-only patchelf. autoPatchelfHook would also swap the interpreter
  # to the store glibc ld.so, and that rewrite segfaults this Go/CGO ELF in
  # ld.so's dl_main before any code runs (glibc 2.44, zero output, exit 139;
  # verified 2026-10-27). Writing RUNPATH while keeping the vanilla
  # /lib64/ld-linux-x86-64.so.2 (the system glibc, same 2.44 the closure
  # pins) makes the ELF bare-executable, which is load-bearing: magpie
  # rewrites ~/.local/share/applications/magpie.desktop on every fresh
  # launch with this exact path (magpie:// scheme self-registration), and a
  # rename-style atomic write replaces the home-manager symlink, so the raw
  # binary must work on its own (bare --help and healthcheck pass,
  # verified 2026-10-28 on a patched copy).
  #
  # The terminal build is static and needs none of this; it is installed
  # straight into $cli and never touches the wrapper below.
  nativeBuildInputs = [
    wrapGAppsHook3
    patchelf
  ];

  buildInputs = libs;

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  # strip -S -p corrupts the GUI ELF after patchelf 0.15.2, leaving its
  # dynamic string table outside the loadable segments (Magpie 0.1.6009).
  dontStrip = true;

  # Libraries ride LD_LIBRARY_PATH instead of an ELF RPATH (see above), added
  # into wrapGAppsHook3's wrapper along with its usual GIO/pixbuf/schema env.
  # wrapGAppsHook3 only wraps binaries under $out, so the cli output stays a
  # bare static ELF.
  preFixup = ''
    gappsWrapperArgs+=(
      --prefix LD_LIBRARY_PATH : ${lib.makeLibraryPath libs}
    )
  '';

  installPhase = ''
    runHook preInstall

    install -Dm0755 $src $out/bin/magpie
    # RUNPATH only, interpreter untouched — see the note above. The wrapper
    # below still carries LD_LIBRARY_PATH for its GIO/pixbuf/schema env; the
    # RUNPATH is what keeps the bare ELF path usable on its own.
    patchelf --set-rpath ${lib.makeLibraryPath libs} $out/bin/magpie
    install -Dm0644 ${icon} $out/share/icons/hicolor/256x256/apps/magpie.png

    # Same entry upstream's install.sh generates; Exec is store-pathed and
    # the magpie:// scheme (import links) is registered by the MimeType line.
    mkdir -p $out/share/applications
    cat > $out/share/applications/magpie.desktop <<EOF
[Desktop Entry]
Type=Application
Name=magpie
Comment=Every agent's model. One place.
Exec=$out/bin/magpie %u
Icon=magpie
StartupWMClass=magpie
Categories=Development;Utility;
MimeType=x-scheme-handler/magpie;
Terminal=false
EOF

    # The terminal build: no GTK/WebKit, no wrapper, no desktop entry.
    install -Dm0755 $srcCli $cli/bin/magpie

    runHook postInstall
  '';

  meta = {
    description = "Model and provider manager for AI coding agents, with a local API gateway";
    homepage = "https://usemagpie.ai";
    changelog = "https://github.com/yetone/magpie-releases/releases/tag/v${version}";
    license = lib.licenses.mit;
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
    mainProgram = "magpie";
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
  };
}
