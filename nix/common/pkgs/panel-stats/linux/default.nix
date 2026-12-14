{
  lib,
  esbuild,
  typescript,
  importNpmLock,
  src,
  stdenvNoCC,
  nodejs,
  python3,
  iproute2,
  iw,
}:

let
  uuid = "panel-stats@lu5je0";
  types = importNpmLock.buildNodeModules {
    npmRoot = ./.;
    inherit nodejs;
  };
in
stdenvNoCC.mkDerivation {
  pname = "gnome-shell-extension-panel-stats";
  version = "1";
  inherit src;
  nativeBuildInputs = [
    typescript
    esbuild
  ];

  buildPhase = ''
    runHook preBuild
    ln -s ${types}/node_modules linux/node_modules
    tsc -p linux
    esbuild linux/${uuid}/extension.ts --bundle --format=esm --packages=external \
      --platform=neutral --target=es2022 --outfile=extension.js
    runHook postBuild
  '';

  doCheck = true;
  nativeCheckInputs = [
    nodejs
    python3
  ];
  checkPhase = ''
    runHook preCheck
    node --check extension.js
    node --test shared/stats.test.mjs linux/tests/linux.test.mjs
    python3 -B linux/tests/test_panel_monitor.py
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    substituteInPlace extension.js \
      --replace-fail /run/current-system/sw/bin/python3 ${python3}/bin/python3
    dest="$out/share/gnome-shell/extensions/${uuid}"
    mkdir -p "$dest"
    cp extension.js linux/${uuid}/{metadata.json,monitor.py,stylesheet.css} "$dest/"
    substituteInPlace "$dest/monitor.py" \
      --replace-fail /run/current-system/sw/bin/ip ${iproute2}/bin/ip \
      --replace-fail /run/current-system/sw/bin/iw ${iw}/bin/iw
    cp -r shared/icons "$dest/"
    runHook postInstall
  '';

  passthru.extensionUuid = uuid;

  meta = {
    description = "GNOME panel CPU and memory indicators with a network history menu";
    platforms = lib.platforms.linux;
  };
}
