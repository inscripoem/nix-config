# NetEase's native Linux beta. Update with scripts/update-versions.sh --only=uuyc.
{ pkgs }:

let
  version = "4.50.0.7156-1";

  # libqjpeg (Qt imageformats plugin) links against the libjpeg v8 ABI;
  # Nixpkgs' default libjpeg-turbo ships libjpeg.so.62 only.
  libjpeg8 = pkgs.libjpeg_turbo.override { enableJpeg8 = true; };
in
pkgs.stdenv.mkDerivation {
  pname = "uuyc";
  inherit version;

  # The release endpoint supplies a signed CDN URL for the current beta.
  src = pkgs.fetchurl {
    name = "nrd-uuyc_${version}_amd64.deb";
    url = "https://api.nrd.nie.163.com/api/v1/release/dl/8?channel=gwqd";
    hash = "sha256-urAsKYFsv02qNhd1QoSaZXVR4ghNZo2vRzIW9OaLkXE=";
  };

  nativeBuildInputs = with pkgs; [
    autoPatchelfHook
    dpkg
    makeWrapper
  ];

  buildInputs = with pkgs; [
    cairo
    dbus
    fontconfig
    freetype
    glib
    libdrm
    libglvnd
    libice
    libjpeg8
    libpulseaudio
    libsm
    libx11
    libxcb
    libxcb-image
    libxcb-keysyms
    libxcb-render-util
    libxcb-util
    libxcb-wm
    libxext
    libxfixes
    libxi
    libxkbcommon
    libxrandr
    libxrender
    stdenv.cc.cc.lib
    systemd
    vulkan-loader
    zstd
  ];

  # The webview host and streamer load these by SONAME.
  runtimeDependencies = with pkgs; [
    gtk3
    webkitgtk_4_1
    libxcomposite
    libxdamage
    libxres
    libxtst
  ];

  dontStrip = true;

  unpackPhase = ''
    runHook preUnpack
    test "$(dpkg-deb -f "$src" Package)" = uuyc
    test "$(dpkg-deb -f "$src" Architecture)" = amd64
    test "$(dpkg-deb -f "$src" Version)" = "$version"
    dpkg-deb --fsys-tarfile "$src" | tar --extract --exclude='./opt/uuyc/libexec/fusermount3'
    runHook postUnpack
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/opt" "$out/bin" "$out/share" "$out/lib/uuyc"
    cp -r opt/uuyc "$out/opt/"
    cp -r usr/share/applications usr/share/icons "$out/share/"
    install -m644 usr/lib/uuyc/install_config.ini "$out/lib/uuyc/"
    install -m755 usr/lib/uuyc/uuyc-gui-session-start "$out/lib/uuyc/"
    install -m755 usr/bin/uuyc usr/bin/uuyc-cli "$out/bin/"

    # Use the same C++ runtime as the Nixpkgs WebKit loaded by this process.
    unlink "$out/opt/uuyc/lib/libgcc_s.so.1"
    unlink "$out/opt/uuyc/lib/libstdc++.so.6"
    ln -s /run/wrappers/bin/fusermount3 "$out/opt/uuyc/libexec/fusermount3"

    substituteInPlace "$out/share/applications/uuyc.desktop" \
      --replace-fail /usr/lib/uuyc/uuyc-gui-session-start "$out/lib/uuyc/uuyc-gui-session-start" \
      --replace-fail /usr/share/icons/ "$out/share/icons/"

    patchShebangs "$out/bin" "$out/lib/uuyc"

    wrapProgram "$out/bin/uuyc" \
      --prefix PATH : ${
        pkgs.lib.makeBinPath [
          pkgs.bubblewrap
          pkgs.coreutils
          pkgs.procps
        ]
      } \
      --set QT_QPA_PLATFORM xcb \
      --set PIPEWIRE_MODULE_DIR "$out/opt/uuyc/lib/pipewire-0.3" \
      --set PIPEWIRE_CONFIG_PREFIX "$out/opt/uuyc/share/pipewire" \
      --set SPA_PLUGIN_DIR "$out/opt/uuyc/lib/spa-0.2"

    wrapProgram "$out/lib/uuyc/uuyc-gui-session-start" \
      --prefix PATH : ${
        pkgs.lib.makeBinPath [
          pkgs.coreutils
          pkgs.dbus
          pkgs.systemd
        ]
      }

    addAutoPatchelfSearchPath "$out/opt/uuyc/lib"
    runHook postInstall
  '';

  meta = with pkgs.lib; {
    description = "NetEase UU Remote desktop client";
    homepage = "https://uuyc.163.com/";
    license = licenses.unfree;
    platforms = [ "x86_64-linux" ];
    mainProgram = "uuyc";
    sourceProvenance = [ sourceTypes.binaryNativeCode ];
  };
}
