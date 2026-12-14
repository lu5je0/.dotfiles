{
  lib,
  esbuild,
  typescript,
  libicns,
  resvg,
  src,
  makeWrapper,
  stdenv,
  nodejs,
}:

stdenv.mkDerivation {
  pname = "panel-stats";
  version = "1";
  inherit src;
  nativeBuildInputs = [
    esbuild
    typescript
    libicns
    makeWrapper
    resvg
  ];

  buildPhase = ''
    runHook preBuild
    mkdir PanelStats.iconset
    for size in 16 32 64 128 256 512; do
      icon="PanelStats.iconset/icon_''${size}x$size"
      resvg -w "$size" darwin/PanelStats.svg "$icon.png"
      resvg -w "$((size * 2))" darwin/PanelStats.svg "$icon@2x.png"
    done
    icnsutil -c icns -o PanelStats.icns PanelStats.iconset
    resvg -w 760 shared/icons/backdrop.svg backdrop@2x.png

    tsc -p darwin
    esbuild darwin/model.ts --bundle --format=iife --global-name=PanelStats \
      --platform=neutral --target=es2022 --outfile=darwin/panel-stats.js
    $CC -O2 -Wall -fobjc-arc -weak-lIOReport -framework AppKit -framework QuartzCore -framework SystemConfiguration -framework IOKit -framework JavaScriptCore \
      darwin/main.m darwin/Login.m darwin/Dashboard.m darwin/Sampler.m darwin/Sensors.m -o panel-stats
    runHook postBuild
  '';

  doCheck = true;
  nativeCheckInputs = [ nodejs ];
  checkPhase = ''
    runHook preCheck
    node --check darwin/panel-stats.js
    node --test shared/stats.test.mjs darwin/model.test.mjs
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    app="$out/Applications/Panel Stats.app/Contents"
    mkdir -p "$app/MacOS" "$app/Resources" "$out/bin"
    cp darwin/Info.plist "$app/"
    cp darwin/panel-stats.js darwin/macmon-LICENSE shared/icons/rings.svg backdrop@2x.png PanelStats.icns "$app/Resources/"
    cp panel-stats "$app/MacOS/"
    makeWrapper "$app/MacOS/panel-stats" "$out/bin/panel-stats"
    runHook postInstall
  '';

  meta = {
    description = "macOS menu bar CPU and memory rings with a system monitor";
    mainProgram = "panel-stats";
    platforms = lib.platforms.darwin;
  };
}
