{
  lib,
  src,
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
  inherit src;
  dontBuild = true;

  doCheck = true;
  nativeCheckInputs = [
    nodejs
    python3
  ];
  checkPhase = ''
    runHook preCheck
    for file in linux/${uuid}/*.js; do node --check "$file"; done
    node --test shared/stats.test.mjs linux/tests/linux.test.mjs
    python3 -B linux/tests/test_panel_monitor.py
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    substituteInPlace linux/${uuid}/monitor.js \
      --replace-fail /run/current-system/sw/bin/python3 ${python3}/bin/python3
    mkdir -p "$out/share/gnome-shell/extensions"
    cp -rLT linux/${uuid} "$out/share/gnome-shell/extensions/${uuid}"
    runHook postInstall
  '';

  passthru.extensionUuid = uuid;

  meta = {
    description = "GNOME panel CPU and memory indicators with a network history menu";
    platforms = lib.platforms.linux;
  };
}
