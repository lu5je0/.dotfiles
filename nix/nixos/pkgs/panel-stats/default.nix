{
  lib,
  stdenvNoCC,
  nodejs,
}:

let
  uuid = "panel-stats@lu5je0";
in
stdenvNoCC.mkDerivation {
  pname = "gnome-shell-extension-panel-stats";
  version = "1";
  src = lib.cleanSource (../../../../gnome + "/${uuid}");
  dontBuild = true;

  doCheck = true;
  nativeCheckInputs = [ nodejs ];
  checkPhase = ''
    runHook preCheck
    node --check extension.js
    EXTENSION_DIR="$PWD" node --test ${../../../../gnome/tests/panel-stats.test.mjs}
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/share/gnome-shell/extensions"
    cp -r -T . "$out/share/gnome-shell/extensions/${uuid}"
    runHook postInstall
  '';

  passthru.extensionUuid = uuid;

  meta = {
    description = "GNOME panel CPU and memory indicators with a network history menu";
    platforms = lib.platforms.linux;
  };
}
