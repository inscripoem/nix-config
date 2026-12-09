# Hermes — Apollo-derived Linux game-streaming host (MrOz59/Hermes).
#
# 0.8.0 replaced the CMake build with mcpp (mcpp-community/mcpp): a pinned
# prebuilt toolchain bundle drives the workspace defined in mcpp.toml, and the
# vendored static ffmpeg, Boost 1.92 and the Qt tray are linked out of a
# reconstructed .toolchain/ tree. The Vue/vite web UI is still built here, but
# by mcpp's hermes-web-assets action with bun instead of a separate npm
# derivation.
#
# Deliberately omitted:
#   - PyroWave (Vulkan AV1 encoder): upstream's optional feature needs a
#     separately built Vulkan SDK; Polaris VCE 3.4 cannot encode AV1, so
#     nothing on briefcase uses it.
#   - CUDA: no NVIDIA hardware on any host.
#
# Update mechanism: scripts/update-versions.sh --only=hermes bumps `version`
# and resolves gitSrc.hash and webDeps.outputHash by building `.#hermes.gitSrc`
# and `.#hermes.webDeps` with placeholder hashes and parsing the `got:` line;
# the libvirtualhid commit is read from scripts/prepare-mcpp-linux-sdk.sh at
# the new tag. The mcpp bundle is pinned separately (update target: mcpp).
{
  lib,
  stdenv,
  stdenvNoCC,
  fetchFromGitHub,
  bun,
  mcpp,
  ninja,
  jq,
  gnutar,
  pkg-config,
  makeWrapper,
  autoPatchelfHook,
  wayland-scanner,
  boost192,
  curl,
  miniupnpc,
  nlohmann_json,
  openssl,
  libopus,
  qt6,
  acl,
  avahi,
  libevdev,
  libpulseaudio,
  libx11,
  libxext,
  libxi,
  libxtst,
  libxfixes,
  libxrandr,
  libxcb,
  libdrm,
  wayland,
  libcap,
  libgbm,
  libva,
  numactl,
  libglvnd,
  pipewire,
  plasma-wayland-protocols,
  linuxHeaders,
  systemd,
  shadow,
  coreutils,
  gnugrep,
  udevCheckHook,
}:
let
  inherit (stdenv.hostPlatform) isLinux;
  version = "0.8.0";

  # Pinned from scripts/prepare-mcpp-linux-sdk.sh in the source tree; the
  # package ships no hash of its own because upstream fetches it by commit.
  libvirtualhid = fetchFromGitHub {
    owner = "MrOz59";
    repo = "libvirtualhid";
    rev = "14ee6c4717d32b678c2983bfa6c54019b944d421";
    hash = "sha256-Z/epYF+df2bSDKwJ489eyJijPk9Ea2yMffryNUyLKVU=";
  };

  gitSrc = fetchFromGitHub {
    owner = "MrOz59";
    repo = "Hermes";
    tag = "v${version}";
    # third-party/* submodules carry the vendored static ffmpeg (build-deps
    # dist snapshot), moonlight-common-c, wayland-protocols, wlr-protocols,
    # libdisplaydevice, tray and the pre-generated glad sources.
    hash = "sha256-+IjWrZhZ0rOHxS4ZSQlOF4hfsqg4YgXRnr4GDNk6Py4=";
    fetchSubmodules = true;
  };

  # Upstream commits bun.lock but not node_modules; mcpp's web-assets action
  # expects the tree to be installed already. Fixed-output because the
  # registry tarball hashes are what pin it.
  webDeps = stdenvNoCC.mkDerivation {
    name = "hermes-webdeps";
    src = "${gitSrc}/src_assets/common/assets/web";

    nativeBuildInputs = [ bun ];
    dontConfigure = true;

    buildPhase = ''
      runHook preBuild
      export BUN_INSTALL_CACHE_DIR="$TMPDIR/bun-cache"
      bun install --frozen-lockfile --no-progress
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      mkdir -p "$out"
      cp -a node_modules "$out/node_modules"
      runHook postInstall
    '';

    outputHashAlgo = "sha256";
    outputHashMode = "recursive";
    outputHash = "sha256-PquczVTNdBKUachzSRoq7dqXTDQp4Nr+v15X44uUztg=";
  };

  # Upstream links the specific static archives listed in
  # mcpp/host/build.mcpp, with the same cxxstd and without ICU.
  boost = boost192.override {
    enableStatic = true;
    enableShared = false;
    enableIcu = false;
    extraB2Args = [ "cxxstd=26" ];
  };
in
stdenv.mkDerivation (finalAttrs: {
  pname = "hermes";
  inherit version;

  strictDeps = true;

  src = gitSrc;

  patches = [
    # The virtual-display layout apply must retry after the driver's mode
    # change invalidates the compositor's configuration serial.
    ./vdisplay-retry.patch
    # Applying the virtual-output layout forced scale 1, discarding a HiDPI
    # compositor scale (e.g. 2x) that the desktop had set. Keep the head's
    # scale; only the mode and position are decided here.
    ./virtual-scale-preserve.patch
    # Absolute-input geometry on wlroots compositors: the resolver only knew
    # kscreen (KWin) and Mutter (GNOME), so on niri the pointer fell back to
    # output-local coordinates whenever the virtual output was not the whole
    # desktop. Read the layout through wlr-output-management.
    ./niri-input-geometry.patch
    # The geometry is resolved once at capture start. Poll it while the
    # stream runs so a compositor layout change republishes the touch port
    # instead of leaving the pointer on stale coordinates.
    ./geometry-refresh.patch
    # Prelogin: the user Hermes cannot reach the greeter compositor, so a
    # greeter-side helper publishes the layout in /run/hermes/greeter-geometry;
    # use it when the compositor geometry is unavailable.
    ./greeter-geometry-fallback.patch
  ];

  postPatch = ''
    # nix-prefetch-git ignores failures of individual submodule updates, so a
    # flaky network can yield a hash-consistent but incomplete tree. Fail here
    # with a clear message instead of an unrelated compile error.
    for required in \
      third-party/build-deps/dist/Linux-x86_64/lib/libavcodec.a \
      third-party/moonlight-common-c/src/RtspParser.c \
      third-party/moonlight-common-c/enet/include/enet/enet.h \
      third-party/nanors/rs.c \
      third-party/nanors/deps/obl/autoshim.h \
      third-party/Simple-Web-Server/server_http.hpp \
      third-party/tray/src/tray_qt.cpp \
      third-party/libdisplaydevice/src/common/include/display_device/types.h \
      third-party/nv-codec-headers/include/ffnvcodec/nvEncodeAPI.h \
      third-party/wlr-protocols/unstable/wlr-screencopy-unstable-v1.xml \
      third-party/wayland-protocols/stable/xdg-shell/xdg-shell.xml
    do
      if [ ! -e "$required" ]; then
        echo "incomplete submodule checkout: missing $required" >&2
        exit 1
      fi
    done

    # Compile the asset root as the final store prefix. stage-install verifies
    # the host binary embeds the same NUL-terminated literal.
    substituteInPlace mcpp/host/build.mcpp \
      --replace-fail '"/usr/share/hermes"' '"${placeholder "out"}/share/hermes"'
    substituteInPlace packaging/linux/stage-install.sh \
      --replace-fail "'/usr/share/hermes\x00'" "'${placeholder "out"}/share/hermes\x00'"

    # The tray draws its state icons from this package; there is no env hook.
    substituteInPlace tools/hermes-tray.cpp \
      --replace-fail '"/usr/share/icons/hicolor/scalable/status/"' \
                     '"${placeholder "out"}/share/icons/hicolor/scalable/status/"'

    # The session broker's locate() only inspects absolute candidates, which
    # do not exist on NixOS. Point them at the store paths of the same tools.
    substituteInPlace tools/hermes-session-broker.cpp \
      --replace-fail '"/usr/bin/nologin"' '"${shadow}/bin/nologin"' \
      --replace-fail '"/usr/sbin/useradd"' '"${shadow}/bin/useradd"' \
      --replace-fail '"/usr/bin/useradd"' '"${shadow}/bin/useradd"' \
      --replace-fail '"/usr/sbin/nologin"' '"${shadow}/bin/nologin"' \
      --replace-fail '"/bin/false"' '"${coreutils}/bin/false"' \
      --replace-fail '"/usr/sbin/userdel"' '"${shadow}/bin/userdel"' \
      --replace-fail '"/usr/bin/userdel"' '"${shadow}/bin/userdel"' \
      --replace-fail '"/usr/bin/systemd-run"' '"${systemd}/bin/systemd-run"' \
      --replace-fail '"/bin/systemd-run"' '"${systemd}/bin/systemd-run"' \
      --replace-fail '"/usr/bin/loginctl"' '"${systemd}/bin/loginctl"' \
      --replace-fail '"/bin/loginctl"' '"${systemd}/bin/loginctl"' \
      --replace-fail '"/usr/bin/systemctl"' '"${systemd}/bin/systemctl"' \
      --replace-fail '"/bin/systemctl"' '"${systemd}/bin/systemctl"'

    # The workspace pins sysroot = "glibc@system", which resolves to "/" and
    # then fails because the Nix sandbox root carries no dynamic loader.
    # Drop it: the stdenv compiler wrapper already points at the pinned glibc,
    # and autoPatchelf rewrites the interpreter afterwards. The same line is
    # also written into MCPP_HOME/config.toml by the prepare step.
    sed -i '/^sysroot = "glibc@system"$/d' mcpp.toml

    # mcpp manifests address every external dependency through .toolchain/.
    # Only the entries the manifests name are reproduced; headers and libs
    # they do not list resolve through the stdenv compiler wrapper.
    mkdir -p .toolchain/fedora/usr/include/qt6 .toolchain/fedora/usr/lib64 \
      .toolchain/linux-headers-7.3.5 .toolchain/boost/stage .toolchain/json-include \
      .toolchain/acl .toolchain/qt6/include/qt6 .toolchain/qt6/lib64 .toolchain/bin
    ln -sfn ${linuxHeaders}/include .toolchain/linux-headers-7.3.5/include
    ln -sfn ${boost.dev}/include/boost .toolchain/boost/boost
    ln -sfn ${boost}/lib .toolchain/boost/stage/lib
    ln -sfn ${nlohmann_json}/include/nlohmann .toolchain/json-include/nlohmann
    ln -sfn ${acl.dev}/include .toolchain/acl/include
    ln -sfn ${acl}/lib .toolchain/acl/lib
    ln -sfn ${libvirtualhid} .toolchain/libvirtualhid

    merge_include() {
      local src="$1"
      ( cd "$src" && find . \( -type f -o -type l \) -print0 ) |
        while IFS= read -r -d "" f; do
          mkdir -p ".toolchain/fedora/usr/include/''${f%/*}"
          ln -sfn "$src/''${f#./}" ".toolchain/fedora/usr/include/''${f#./}"
        done
    }
    merge_include ${curl.dev}/include
    merge_include ${openssl.dev}/include
    merge_include ${libpulseaudio.dev}/include
    merge_include ${libx11.dev}/include
    merge_include ${libxext.dev}/include
    merge_include ${libxi.dev}/include
    merge_include ${libxtst}/include
    merge_include ${libxfixes.dev}/include
    merge_include ${libxrandr.dev}/include
    merge_include ${libxcb.dev}/include
    merge_include ${libva.dev}/include
    merge_include ${systemd.dev}/include
    merge_include ${acl.dev}/include
    merge_include ${libcap.dev}/include
    merge_include ${libdrm.dev}/include
    merge_include ${libopus.dev}/include
    merge_include ${pipewire.dev}/include
    merge_include ${libevdev}/include
    merge_include ${libgbm}/include
    merge_include ${miniupnpc}/include
    merge_include ${numactl.dev}/include

    merge_lib() {
      find "$1/lib" -maxdepth 1 \( -type f -o -type l \) -name '*.so*' \
        -exec ln -sfn {} .toolchain/fedora/usr/lib64/ \;
    }
    merge_lib ${curl.out}
    merge_lib ${miniupnpc}
    merge_lib ${libopus}
    merge_lib ${libdrm}
    merge_lib ${libcap.lib}
    merge_lib ${libva.out}
    merge_lib ${libx11}
    merge_lib ${libxext}
    merge_lib ${libxi}
    merge_lib ${libxtst}
    merge_lib ${libxfixes}
    merge_lib ${libxrandr}
    merge_lib ${libxcb}
    merge_lib ${pipewire.out}
    merge_lib ${libpulseaudio.out}
    merge_lib ${systemd.out}
    merge_lib ${openssl.out}
    merge_lib ${acl.out}
    merge_lib ${libevdev}
    merge_lib ${libglvnd}
    merge_lib ${libgbm}
    merge_lib ${wayland}
    merge_lib ${numactl}

    for d in QtCore QtGui QtWidgets QtConcurrent; do
      ln -sfn ${qt6.qtbase}/include/$d .toolchain/fedora/usr/include/qt6/$d
      ln -sfn ${qt6.qtbase}/include/$d .toolchain/qt6/include/qt6/$d
    done
    ln -sfn ${qt6.qtsvg}/include/QtSvg .toolchain/fedora/usr/include/qt6/QtSvg
    find ${qt6.qtbase}/lib ${qt6.qtsvg}/lib -maxdepth 1 -name 'libQt6*.so*' \
      -exec ln -sfn {} .toolchain/fedora/usr/lib64/ \;
    find ${qt6.qtbase}/lib ${qt6.qtsvg}/lib -maxdepth 1 -name 'libQt6*.so*' \
      -exec ln -sfn {} .toolchain/qt6/lib64/ \;

    # vite writes its cache under node_modules/.vite, so this must be a real
    # writable copy, not a symlink to the fixed-output store path.
    cp -a --reflink=auto ${webDeps}/node_modules \
      src_assets/common/assets/web/node_modules

    # `bun run` spawns node_modules/.bin/vite, whose #!/usr/bin/env node
    # shebang cannot execute in the Nix sandbox. Run vite's entry point with
    # bun directly instead.
    substituteInPlace src_assets/common/assets/web/package.json \
      --replace-fail '"build": "bun --bun vite build"' \
                     '"build": "bun ./node_modules/vite/bin/vite.js build"'
  '';

  dontConfigure = true;

  buildPhase = ''
    runHook preBuild

    export HOME="$TMPDIR/home"
    export XDG_RUNTIME_DIR="$TMPDIR/runtime"
    mkdir -p "$HOME" "$XDG_RUNTIME_DIR"
    chmod 700 "$XDG_RUNTIME_DIR"

    # mcpp writes its engine, caches and registry state into MCPP_HOME.
    export MCPP_HOME="$TMPDIR/mcpp-home"
    mkdir -p "$MCPP_HOME"
    cp -a ${mcpp}/. "$MCPP_HOME/"
    chmod -R u+w "$MCPP_HOME"
    export MCPP_TOOLCHAIN="path:$PWD/.toolchain"
    export PATH="$MCPP_HOME/bin:$PATH"

    export HERMES_MCPP_WAYLAND_SCANNER=${wayland-scanner.bin}/bin/wayland-scanner
    export HERMES_MCPP_KWIN_PROTOCOLS=${plasma-wayland-protocols}/share/plasma-wayland-protocols
    export HERMES_MCPP_QT_MOC=${qt6.qtbase}/libexec/moc

    # Skip generate-version.sh's git fallback (the source has no .git).
    export BRANCH=main
    export BUILD_VERSION=${version}
    export COMMIT=${gitSrc.rev}

    bash scripts/prepare-mcpp-ci.sh
    # See postPatch: the sandbox root has no loader for glibc@system.
    sed -i '/^sysroot = "glibc@system"$/d' "$MCPP_HOME/config.toml"

    mkdir -p "$TMPDIR/results"
    keep_result() {
      local dest="$1" result
      result="$(jq -er '.data.result | strings | select(length > 0)' target/.last-result.json)"
      rm -rf "$dest"
      mkdir -p "$dest"
      cp -- "$result" "$(dirname -- "$result")/resolution.json" "$dest/"
    }

    # One configuration per invocation; each build replaces .last-result.json,
    # so snapshot before the next one.
    mcpp build --offline --profile arch-package -p hermes-host \
      --features kwin,package-assets,tray,xtest
    keep_result "$TMPDIR/results/host"

    mcpp build --offline --profile arch-package -p hermes-tray
    keep_result "$TMPDIR/results/tray"

    mcpp build --offline --profile arch-package \
      -p hermes-kms-card-broker -p hermes-session-broker \
      -p hermes-detached-session -p hermes-gamemode
    keep_result "$TMPDIR/results/tools"

    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall

    # stage-install refuses pkg-config values outside /usr; give it a private
    # .pc set describing the FHS-shaped payload it is about to build.
    export PKG_CONFIG_PATH=""
    export PKG_CONFIG_LIBDIR="$TMPDIR/pc"
    mkdir -p "$PKG_CONFIG_LIBDIR"
    cat > "$PKG_CONFIG_LIBDIR/udev.pc" <<EOF
    Name: udev
    Description: udev
    Version: 1
    udev_dir=/usr/lib/udev
    EOF
    cat > "$PKG_CONFIG_LIBDIR/systemd.pc" <<EOF
    Name: systemd
    Description: systemd
    Version: 1
    systemd_user_unit_dir=/usr/lib/systemd/user
    systemd_system_unit_dir=/usr/lib/systemd/system
    sysusers_dir=/usr/lib/sysusers.d
    modules_load_dir=/usr/lib/modules-load.d
    EOF

    bash packaging/linux/stage-install.sh \
      --mcpp "$TMPDIR/payload" \
      --result "$TMPDIR/results/host/result.json" \
      --result "$TMPDIR/results/tray/result.json" \
      --result "$TMPDIR/results/tools/result.json" \
      --tray

    mkdir -p "$out"
    cp -a "$TMPDIR/payload/usr/." "$out/"

    # Payload paths are FHS-shaped; rewrite the ones that must resolve at
    # runtime on NixOS.
    substituteInPlace "$out/lib/udev/rules.d/99-hermes-session-input.rules" \
      --replace-fail '/usr/bin/hermes-session-broker' "$out/bin/hermes-session-broker"
    substituteInPlace "$out/share/polkit-1/rules.d/11-hermes-detached-allow.rules" \
      --replace-fail '"/usr/bin/grep"' '"${gnugrep}/bin/grep"'
    for f in "$out"/lib/systemd/system/hermes-*.service; do
      substituteInPlace "$f" --replace-fail 'ExecStart=/usr/bin/' "ExecStart=$out/bin/"
    done
    substituteInPlace "$out/lib/systemd/user/hermes.service" \
      --replace-fail 'ExecStartPre=/bin/sleep 5' "ExecStartPre=${coreutils}/bin/sleep 5" \
      --replace-fail 'ExecStart=hermes' "ExecStart=$out/bin/hermes" \
      --replace-fail 'ExecStopPost=-/usr/bin/hermes-monitor-recovery' \
                     "ExecStopPost=-$out/bin/hermes-monitor-recovery"
    substituteInPlace "$out/share/applications/io.github.mroz59.Hermes.desktop" \
      --replace-fail 'Exec=/usr/bin/env systemctl start --user hermes' \
                     "Exec=${systemd}/bin/systemctl start --user hermes" \
      --replace-fail 'gio launch /usr/share/applications/' \
                     "gio launch $out/share/applications/"
    substituteInPlace "$out/share/applications/io.github.mroz59.Hermes.terminal.desktop" \
      --replace-fail 'Exec=hermes' "Exec=$out/bin/hermes"
    substituteInPlace "$out/share/applications/io.github.mroz59.Hermes.GameMode.desktop" \
      --replace-fail 'Exec=/usr/bin/hermes-gamemode' "Exec=$out/bin/hermes-gamemode"

    runHook postInstall
  '';

  nativeBuildInputs = [
    bun
    mcpp
    ninja
    jq
    gnutar
    pkg-config
    makeWrapper
    wayland-scanner.bin
    qt6.wrapQtAppsHook
  ]
  ++ lib.optionals isLinux [ autoPatchelfHook ];

  buildInputs = [
    curl.out
    miniupnpc
    nlohmann_json
    openssl.out
    libopus
    qt6.qtbase
    qt6.qtsvg
  ]
  ++ lib.optionals isLinux [
    acl.out
    libevdev
    libpulseaudio
    libx11
    libxext
    libxi
    libxtst
    libxfixes
    libxrandr
    libxcb
    libdrm
    wayland
    libcap.lib
    libgbm
    libva.out
    numactl
    pipewire.out
    systemd.out
    linuxHeaders
  ];

  runtimeDependencies = lib.optionals isLinux [
    stdenv.cc.cc.lib # libstdc++/libgcc_s for autoPatchelf
    avahi
    libgbm
    libxrandr
    libxcb
    libglvnd
  ];

  dontWrapQtApps = true;

  postFixup = ''
    wrapProgram "$out/bin/hermes-tray" "''${qtWrapperArgs[@]}"
  '';

  doInstallCheck = isLinux;

  nativeInstallCheckInputs = lib.optionals isLinux [ udevCheckHook ];

  passthru = {
    inherit gitSrc webDeps libvirtualhid;
  };

  meta = {
    description = "Apollo-derived Linux game-streaming host with virtual display support, for Moonlight/Artemis/Hestia";
    homepage = "https://github.com/MrOz59/Hermes";
    changelog = "https://github.com/MrOz59/Hermes/blob/main/CHANGELOG.md";
    license = lib.licenses.gpl3Only;
    mainProgram = "hermes";
    platforms = [ "x86_64-linux" ];
  };
})
