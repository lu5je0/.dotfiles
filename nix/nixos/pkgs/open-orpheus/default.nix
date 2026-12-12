{
  lib,
  stdenv,
  fetchurl,
  asar,
  autoPatchelfHook,
  dpkg,
  makeWrapper,
  wrapGAppsHook3,
  alsa-lib,
  at-spi2-core,
  cairo,
  cups,
  dbus,
  expat,
  glib,
  gtk3,
  libgbm,
  libglvnd,
  libpulseaudio,
  librsvg,
  libsecret,
  libx11,
  libxcb,
  libxcomposite,
  libxdamage,
  libxext,
  libxfixes,
  libxkbcommon,
  libxrandr,
  nspr,
  nss,
  pango,
  systemd,
  xdg-utils,
}:

let
  version = "0.22.0";
  desktopId = "io.github.yucling.open-orpheus";
in
stdenv.mkDerivation {
  pname = "open-orpheus";
  inherit version;

  src = fetchurl {
    url = "https://github.com/YUCLing/open-orpheus/releases/download/v${version}/open-orpheus_${version}-1_amd64.deb";
    hash = "sha256-b7JYJW/GQpsbJ4D+S7Pmze+594xiNAa5A1D81ae6LTk=";
  };

  nativeBuildInputs = [
    asar
    autoPatchelfHook
    dpkg
    librsvg
    makeWrapper
    wrapGAppsHook3
  ];

  buildInputs = [
    alsa-lib
    at-spi2-core
    cairo
    cups
    dbus
    expat
    glib
    gtk3
    libgbm
    libx11
    libxcb
    libxcomposite
    libxdamage
    libxext
    libxfixes
    libxkbcommon
    libxrandr
    nspr
    nss
    pango
    stdenv.cc.cc.lib
    systemd
  ];

  dontStrip = true;
  dontWrapGApps = true;
  unpackPhase = ''
    runHook preUnpack
    # Nix store 不支持 setuid，Electron 使用用户命名空间沙箱。
    dpkg-deb --fsys-tarfile "$src" | tar -x --exclude=chrome-sandbox
    runHook postUnpack
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/bin"
    cp -r usr/lib usr/share "$out/"

    resources="$out/lib/open-orpheus/resources"
    asar extract "$resources/app.asar" app

    # 原生 compositor 在 Wayland 上再次显示窗口时重复注册同名 toplevel。
    # 改用应用自带的本地窗口位置存储，保留单实例唤回。
    substituteInPlace app/.vite/build/placement-*.js \
      --replace-fail 'q = Y(),' 'q = new G(),'

    # 托盘使用和桌面启动项相同的图标，避免启动时传入空图像。
    rsvg-convert -w 128 -h 128 ${../../modules/desktop-icons/icons/netease-cloud-music.svg} \
      -o "$resources/tray.png"
    substituteInPlace app/.vite/build/tray-*.js \
      --replace-fail 's.createFromPath(v)' 's.createFromPath(r(process.resourcesPath, "tray.png"))' \
      --replace-fail 'e = T(e), x = e' 'e = C, x = e'
    asar pack app "$resources/app.asar" --unpack '*.node'

    # 保留 GNOME 收藏和桌面图标覆盖使用的 ID。
    mv "$out/share/applications/open-orpheus.desktop" "$out/share/applications/${desktopId}.desktop"
    substituteInPlace "$out/share/applications/${desktopId}.desktop" \
      --replace-fail "Exec=open-orpheus %U" "Exec=$out/bin/open-orpheus %U" \
      --replace-fail "StartupNotify=true" "StartupWMClass=open-orpheus"
    runHook postInstall
  '';

  postFixup = ''
    makeWrapper "$out/lib/open-orpheus/open-orpheus" "$out/bin/open-orpheus" \
      "''${gappsWrapperArgs[@]}" \
      --prefix PATH : "${lib.makeBinPath [ xdg-utils ]}" \
      --prefix LD_LIBRARY_PATH : "${
        lib.makeLibraryPath [
          libglvnd
          libpulseaudio
          libsecret
        ]
      }:/run/opengl-driver/lib"
  '';

  meta = {
    description = "Open-source NetEase Cloud Music desktop client";
    homepage = "https://github.com/YUCLing/open-orpheus";
    license = lib.licenses.mit;
    mainProgram = "open-orpheus";
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
