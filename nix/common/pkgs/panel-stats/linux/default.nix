{
  lib,
  esbuild,
  typescript,
  importNpmLock,
  src,
  stdenvNoCC,
  nodejs,
  panel,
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
  ];
  checkPhase = ''
    runHook preCheck
    node --check extension.js
    node --test linux/tests/linux.test.mjs
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    substituteInPlace extension.js \
      --replace-fail '@panel-stats-gpui@' "${panel}/bin/panel-stats-gpui"
    dest="$out/share/gnome-shell/extensions/${uuid}"
    mkdir -p "$dest"
    cp extension.js linux/${uuid}/{metadata.json,stylesheet.css} "$dest/"
    runHook postInstall
  '';

  passthru.extensionUuid = uuid;

  meta = {
    description = "GNOME panel CPU and memory indicators with a network history menu";
    platforms = lib.platforms.linux;
  };
}
