{
  lib,
  stdenvNoCC,
  glib,
  nodejs,
}:

let
  uuid = "stage-manager@lu5je0";
in
stdenvNoCC.mkDerivation {
  pname = "gnome-shell-extension-stage-manager";
  version = "0-unstable";
  src = lib.cleanSourceWith {
    src = lib.cleanSource (../../../../gnome + "/${uuid}");
    filter = path: _type: baseNameOf path != "gschemas.compiled";
  };

  nativeBuildInputs = [ glib ];
  buildPhase = ''
    runHook preBuild
    glib-compile-schemas --strict schemas
    runHook postBuild
  '';

  doCheck = true;
  nativeCheckInputs = [ nodejs ];
  checkPhase = ''
    runHook preCheck
    for file in *.js; do
      node --check "$file"
    done
    node --test tests/stage-manager.test.mjs
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    dest="$out/share/gnome-shell/extensions/${uuid}"
    mkdir -p "$dest"
    cp -r *.js metadata.json schemas "$dest/"
    runHook postInstall
  '';

  passthru.extensionUuid = uuid;
  meta = {
    description = "Window groups with perspective previews for GNOME Shell";
    platforms = lib.platforms.linux;
  };
}
