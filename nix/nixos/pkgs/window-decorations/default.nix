{
  lib,
  stdenvNoCC,
  nodejs,
}:

let
  uuid = "window-decorations@lu5je0";
in
stdenvNoCC.mkDerivation {
  pname = "gnome-shell-extension-window-decorations";
  version = "1";
  src = lib.cleanSource (../../../../gnome + "/${uuid}");
  dontBuild = true;
  doCheck = true;
  nativeCheckInputs = [ nodejs ];

  checkPhase = ''
    runHook preCheck
    for file in *.js; do
      node --check "$file"
    done
    node --test tests/*.test.mjs
    node --input-type=module -e "import {parseRules} from './rules.js';
      import {readFileSync} from 'node:fs';
      parseRules(readFileSync('${./config.json}', 'utf8'))"
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    dest="$out/share/gnome-shell/extensions/${uuid}"
    mkdir -p "$dest"
    cp *.js metadata.json "$dest/"
    install -m644 ${./config.json} "$dest/config.json"
    install -Dm755 ${./window-decorations.sh} "$out/bin/window-decorations"
    runHook postInstall
  '';

  passthru.extensionUuid = uuid;
  meta = {
    description = "Rounded windows and focus-sensitive shadows for GNOME Shell";
    mainProgram = "window-decorations";
    platforms = lib.platforms.linux;
  };
}
