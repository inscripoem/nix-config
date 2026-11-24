# Official open-source ZCode CLI (TUI + Web), built from the zai-org/ZCode
# pnpm monorepo — the terminal counterpart the desktop distribution does not
# ship (its embedded glm/zcode.cjs lacks @zcode/tui). Build recipe mirrors
# AUR zcode-cli: frozen-lockfile install without lifecycle scripts (native
# deps arrive as prebuilt packages), tsc -b for the shared package, then the
# upstream build:zcode packer whose output tarball bundles runtime +
# node_modules.
#
# 4.0.0's credential cipher loads @napi-rs/keyring, whose optional
# @napi-rs/keyring-linux-x64-gnu platform package is pruned by the upstream
# tarball. Install the npm platform package's keyring.linux-x64-gnu.node
# explicitly; without it login fails with a misleading "System credential
# storage is unavailable". The install-phase version check fails loudly when
# a zcode bump changes @napi-rs/keyring; update-versions.sh bumps both.
{
  lib,
  stdenv,
  fetchurl,
  fetchPnpmDeps,
  nodejs_24,
  pnpm_10,
  pnpmConfigHook,
  makeWrapper,
  autoPatchelfHook,
}:
let
  pname = "zcode-cli";
  version = "4.0.0";

  # Transitive dependency of zcode 4.0.0. The platform package is absent from
  # the upstream tarball and pnpmDeps; keep this in sync with the
  # @napi-rs/keyring package inside the tarball (installPhase checks it).
  keyringVersion = "2.1.2";

  src = fetchurl {
    url = "https://github.com/zai-org/ZCode/archive/refs/tags/v${version}.tar.gz";
    hash = "sha256-+co5pRsLMYH5efRmKAEjzbPpZMDz7QZ27enjng20jVs=";
  };

  keyringNative = fetchurl {
    url = "https://registry.npmjs.org/@napi-rs/keyring-linux-x64-gnu/-/keyring-linux-x64-gnu-${keyringVersion}.tgz";
    hash = "sha256-1fynwHU2TNt28zL9tTJ0vTIOFq7yd49F7TALQquZUy0=";
  };

  # pnpm 10, not the nixpkgs default 12: upstream pins pnpm@10.33.2 and the
  # lockfile encodes `pnpm.overrides` from package.json, which pnpm 12 no
  # longer reads (ERR_PNPM_LOCKFILE_CONFIG_MISMATCH under --frozen-lockfile).
  pnpmDeps = fetchPnpmDeps {
    inherit version src;
    pname = "${pname}";
    pnpm = pnpm_10;
    fetcherVersion = 4;
    hash = "sha256-HSg8yh7kmdRd9qbIEl+Amjv+s6imU3KkTK0Z+BTFH2c=";
  };
in
stdenv.mkDerivation {
  inherit pname version src pnpmDeps;
  sourceRoot = "ZCode-${version}";

  nativeBuildInputs = [
    nodejs_24
    pnpm_10
    pnpmConfigHook
    makeWrapper
    autoPatchelfHook
  ];

  # Prebuilt native modules (node-pty/sharp/koffi/keyring) target glibc; give
  # their DT_NEEDED a resolvable libstdc++/libgcc. Anything exotic surfaces in
  # the autoPatchelf error list and goes into autoPatchelfIgnoreMissingDeps.
  buildInputs = [ stdenv.cc.cc.lib ];

  env = {
    HUSKY = "0";
    CI = "1";
    NODE_OPTIONS = "--max-old-space-size=8192";
  };

  # pnpmConfigHook patches only the root node_modules/.bin; workspace-local
  # .bin dirs (apps/*/packages/*/node_modules/.bin) keep #!/usr/bin/env,
  # which does not exist in the build sandbox.
  preBuild = ''
    patchShebangs --build apps packages
  '';

  buildPhase = ''
    runHook preBuild
    pnpm exec tsc -b packages/shared
    pnpm --filter "@zcode/cli..." build
    pnpm --filter "@zcode/server..." build
    pnpm --filter "@zcode/web..." build
    pnpm build:zcode --skip-build \
      --base-url "https://github.com/zai-org/ZCode/releases/download/v${version}/" \
      --out-dir dist/zcode
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p $out/lib
    tar -xzf dist/zcode/releases/${version}/zcode-${version}.tar.gz -C $out/lib

    # @napi-rs/keyring's optional linux-x64-gnu package is pruned upstream;
    # install its native binding where @napi-rs/keyring/index.js looks first.
    keyringFound=$(${nodejs_24}/bin/node -p \
      "require('$out/lib/zcode/agent/node_modules/@napi-rs/keyring/package.json').version")
    if [ "$keyringFound" != "${keyringVersion}" ]; then
      echo "zcode-cli: @napi-rs/keyring is $keyringFound, expected ${keyringVersion}; update keyringVersion/keyringNative" >&2
      exit 1
    fi
    tar -xzf ${keyringNative} -C $out/lib/zcode/agent/node_modules/@napi-rs/keyring \
      --strip-components=1 package/keyring.linux-x64-gnu.node

    makeWrapper ${nodejs_24}/bin/node $out/bin/zcode \
      --add-flags $out/lib/zcode/bin/zcode.mjs
    runHook postInstall
  '';

  meta = {
    description = "Official ZCode CLI (TUI + Web) built from source";
    homepage = "https://github.com/zai-org/ZCode";
    license = lib.licenses.asl20;
    platforms = [ "x86_64-linux" ];
    mainProgram = "zcode";
  };
}
