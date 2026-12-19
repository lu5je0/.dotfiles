{
  lib,
  stdenvNoCC,
  glib,
  gjs,
  dbus,
  nodejs,
}:

let
  uuid = "tray-shelf@lu5je0";
in
stdenvNoCC.mkDerivation {
  pname = "gnome-shell-extension-tray-shelf";
  version = "0-unstable";
  src = lib.cleanSourceWith {
    src = lib.cleanSource (../../../../gnome + "/${uuid}");
    filter = path: _type: baseNameOf path != "config.ini";
  };

  nativeBuildInputs = [ glib ];
  buildPhase = ''
    runHook preBuild
    glib-compile-schemas --strict schemas
    runHook postBuild
  '';

  doCheck = true;
  nativeCheckInputs = [
    nodejs
    gjs
    dbus
  ];
  checkPhase = ''
    runHook preCheck
    for file in *.js; do
      node --check "$file"
    done
    EXTENSION_DIR="$PWD" node --test ${../../../../gnome/tests/tray-shelf.test.mjs}
    EXTENSION_DIR="$PWD" dbus-run-session --config-file=${dbus}/share/dbus-1/session.conf -- gjs -m ${../../../../gnome/tests/tray-watcher.js}
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    dest="$out/share/gnome-shell/extensions/${uuid}"
    mkdir -p "$dest"
    cp -r *.js metadata.json stylesheet.css schemas "$dest/"
    runHook postInstall
  '';

  passthru.extensionUuid = uuid;
  meta = {
    description = "GNOME Shell tray with draggable StatusNotifierItems and per-app icons";
    platforms = lib.platforms.linux;
  };
}
