{
  lib,
  panel,
  libicns,
  rcodesign,
  resvg,
  src,
  makeWrapper,
  stdenv,
}:

stdenv.mkDerivation {
  pname = "panel-stats";
  version = "1";
  inherit src;
  nativeBuildInputs = [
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

    $CC -O2 -Wall -fobjc-arc -fblocks -framework AppKit -framework CoreLocation -framework QuartzCore \
      darwin/main.m darwin/Login.m darwin/Rings.m -o panel-stats
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    app="$out/Applications/Panel Stats.app/Contents"
    mkdir -p "$app/MacOS" "$app/Resources" "$out/bin"
    cp darwin/Info.plist "$app/"
    cp darwin/macmon-LICENSE PanelStats.icns "$app/Resources/"
    cp ${panel}/bin/panel-stats-gpui "$app/MacOS/"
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
