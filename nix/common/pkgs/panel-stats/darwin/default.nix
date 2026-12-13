{
  lib,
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

    # JavaScriptCore 的 JSContext 加载普通脚本，和扩展复用同一份计算逻辑。
    sed 's/^export //' shared/stats.js > darwin/panel-stats.js
    cat darwin/model.js >> darwin/panel-stats.js
    $CC -O2 -Wall -fobjc-arc -framework AppKit -framework QuartzCore -framework SystemConfiguration -framework IOKit -framework JavaScriptCore \
      darwin/main.m darwin/Login.m darwin/Dashboard.m darwin/Sampler.m -o panel-stats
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
    cp -r shared/icons "$app/Resources/"
    cp darwin/panel-stats.js PanelStats.icns "$app/Resources/"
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
