# Modern C++23 build tool from mcpp-community (not nixpkgs' mcpp C
# preprocessor), installed as the upstream prebuilt bundle. Version and hash
# are updated by scripts/update-versions.sh (target: mcpp).
{ stdenvNoCC, fetchurl, lib }:

let
  version = "2026.11.21.1";
in
stdenvNoCC.mkDerivation {
  pname = "mcpp";
  inherit version;

  src = fetchurl {
    url = "https://github.com/mcpp-community/mcpp/releases/download/v${version}/mcpp-${version}-linux-x86_64.tar.gz";
    hash = "sha256-uv7/+2ZRtH4+G+DIXxLfCRqeYNj2NVN8aBIpXcIyesI=";
  };

  sourceRoot = "mcpp-${version}-linux-x86_64";

  dontStrip = true;

  # Both ELF payloads are static musl builds (no dynamic section), so no
  # autoPatchelfHook is needed. Keep the bundle layout intact: consumers copy
  # the whole output as MCPP_HOME and invoke $MCPP_HOME/registry/bin/xlings.
  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    cp -a ./. "$out/"
    runHook postInstall
  '';

  meta = {
    description = "Modern C++23 build tool and package manager (prebuilt bundle)";
    homepage = "https://github.com/mcpp-community/mcpp";
    license = lib.licenses.asl20;
    platforms = [ "x86_64-linux" ];
    mainProgram = "mcpp";
  };
}
