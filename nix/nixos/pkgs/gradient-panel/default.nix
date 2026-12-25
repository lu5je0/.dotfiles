{
  lib,
  stdenvNoCC,
  nodejs,
}:

let
  uuid = "gradient-panel@lu5je0";
in
stdenvNoCC.mkDerivation {
  pname = "gnome-shell-extension-gradient-panel";
  version = "0-unstable";
  src = lib.cleanSource (../../../../gnome + "/${uuid}");
  dontBuild = true;

  doCheck = true;
  nativeCheckInputs = [ nodejs ];
  checkPhase = ''
    runHook preCheck
    node --check extension.js
    node --test tests/contrast.test.mjs
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    dest="$out/share/gnome-shell/extensions/${uuid}"
    mkdir -p "$dest"
    cp extension.js contrast.js stylesheet.css metadata.json "$dest/"
    runHook postInstall
  '';

  passthru.extensionUuid = uuid;
  meta = {
    description = "Wallpaper-aware GNOME panel with a soft gradient behind the status icons";
    platforms = lib.platforms.linux;
  };
}
