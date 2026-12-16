{
  lib,
  esbuild,
  typescript,
  libicns,
  rcodesign,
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
    rcodesign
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

    tsc -p darwin
    esbuild darwin/model.ts --bundle --format=iife --global-name=PanelStats \
      --platform=neutral --target=es2022 --outfile=darwin/panel-stats.js
    $CC -O2 -Wall -fobjc-arc -weak-lIOReport -framework AppKit -framework CoreWLAN -framework CoreLocation -framework QuartzCore -framework SystemConfiguration -framework IOKit -framework JavaScriptCore \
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
    cp darwin/panel-stats.js darwin/macmon-LICENSE PanelStats.icns "$app/Resources/"
    cp shared/icons/*.svg "$app/Resources/"
    cp panel-stats "$app/MacOS/"
    makeWrapper "$app/MacOS/panel-stats" "$out/bin/panel-stats"
    runHook postInstall
  '';

  # 在可执行文件完成修整后，将定位用途说明和应用标识一起签入应用包。
  postFixup = ''
    rcodesign sign "$out/Applications/Panel Stats.app"
  '';

  meta = {
    description = "macOS menu bar CPU and memory rings with a system monitor";
    mainProgram = "panel-stats";
    platforms = lib.platforms.darwin;
  };
}
