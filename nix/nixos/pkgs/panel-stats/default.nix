{
  lib,
  stdenvNoCC,
  nodejs,
  python3,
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
  nativeCheckInputs = [
    nodejs
    python3
  ];
  checkPhase = ''
    runHook preCheck
    for file in *.js; do node --check "$file"; done
    EXTENSION_DIR="$PWD" node --test ${../../../../gnome/tests/panel-stats.test.mjs}
    EXTENSION_DIR="$PWD" python3 -B ${../../../../gnome/tests/test_panel_monitor.py}
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    substituteInPlace monitor.js \
      --replace-fail /run/current-system/sw/bin/python3 ${python3}/bin/python3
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
