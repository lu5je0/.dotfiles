{
  lib,
  stdenvNoCC,
  glib,
  nodejs,
}:

let
  uuid = "glass-dock@lu5je0";
in
stdenvNoCC.mkDerivation {
  pname = "gnome-shell-extension-glass-dock";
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
    node --test tests/glass-dock.test.mjs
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
    description = "A refractive application dock with launch feedback for GNOME Shell";
    platforms = lib.platforms.linux;
  };
}
