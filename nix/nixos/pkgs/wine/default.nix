{
  desktop-file-utils,
  glib,
  makeWrapper,
  noto-fonts-cjk-sans,
  pkg-config,
  runCommandCC,
  symlinkJoin,
  vista-fonts-chs,
  wineWow64Packages,
  writeText,
  xrdb,
}:

let
  wine = wineWow64Packages.stable;
  cjk = noto-fonts-cjk-sans.override { static = true; };
  # 只重编桌面集成和字体匹配模块，复用相同版本的其余组件。
  desktop = wine.overrideAttrs (old: {
    pname = "wine-x11-desktop";
    patches = (old.patches or [ ]) ++ [ ./desktop.patch ];
    postPatch = (old.postPatch or "") + ''
      cp ${./tray.h} programs/explorer/tray.h
      substituteInPlace programs/winemenubuilder/winemenubuilder.c \
        --replace-fail '"update-desktop-database"' '"${desktop-file-utils}/bin/update-desktop-database"'
    '';
    buildPhase = ''
      make -j"$NIX_BUILD_CORES" programs/explorer/x86_64-windows/explorer.exe dlls/win32u/win32u.so \
        programs/winemenubuilder/x86_64-windows/winemenubuilder.exe \
        dlls/dwrite/{x86_64,i386}-windows/dwrite.dll
    '';
    installPhase = ''
      for arch in x86_64 i386; do
        install -Dm644 "dlls/dwrite/$arch-windows/dwrite.dll" "$out/$arch-windows/dwrite.dll"
      done
      install -Dm644 programs/explorer/x86_64-windows/explorer.exe "$out/explorer.exe"
      install -Dm644 programs/winemenubuilder/x86_64-windows/winemenubuilder.exe "$out/winemenubuilder.exe"
      install -Dm755 dlls/win32u/win32u.so "$out/win32u.so"
    '';
    postInstall = "";
  });
  tray =
    runCommandCC "wine-x11-tray"
      {
        nativeBuildInputs = [ pkg-config ];
        buildInputs = [ glib ];
      }
      ''
        mkdir -p "$out"
        cp ${./tray.h} tray.h
        $CC -Wall -Werror -O2 -fPIC -shared -o "$out/explorer.so" ${./tray.c} \
          -I. $(pkg-config --cflags --libs gio-2.0)
      '';
  fonts = writeText "wine-fonts.conf" ''
    <?xml version="1.0"?>
    <!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
    <fontconfig>
      <dir>${vista-fonts-chs}/share/fonts</dir>
      <dir>${cjk}/share/fonts</dir>
      <include>/etc/fonts/fonts.conf</include>
      <alias binding="strong">
        <family>sans-serif</family>
        <prefer><family>Microsoft YaHei</family></prefer>
      </alias>
    </fontconfig>
  '';
in
symlinkJoin {
  name = "wine-x11-${wine.version}";
  paths = [ wine ];
  nativeBuildInputs = [ makeWrapper ];
  postBuild = ''
    # Wine 通过加载器和 ntdll.so 的真实路径查找同一安装目录下的内置模块。
    unix="$out/lib/wine/x86_64-unix"
    for file in bin/wine lib/wine/x86_64-unix/{wine,wine-preloader,ntdll.so}; do
      cp --remove-destination "${wine}/$file" "$out/$file"
    done
    for arch in x86_64 i386; do
      ln -sfn "${desktop}/$arch-windows/dwrite.dll" "$out/lib/wine/$arch-windows/dwrite.dll"
    done
    ln -sfn ${desktop}/explorer.exe "$out/lib/wine/x86_64-windows/explorer.exe"
    ln -sfn ${desktop}/winemenubuilder.exe "$out/lib/wine/x86_64-windows/winemenubuilder.exe"
    ln -sfn ${desktop}/win32u.so "$unix/win32u.so"
    ln -s ${tray}/explorer.so "$unix/explorer.so"
    mv "$out/bin/wine" "$out/bin/.wine"
    # XWayland 使用原生分辨率，Wine 应按 XSettings 的实际 DPI 绘制。
    makeWrapper "$out/bin/.wine" "$out/bin/wine" \
      --inherit-argv0 --unset WAYLAND_DISPLAY --unset WAYLAND_SOCKET --set FONTCONFIG_FILE ${fonts} \
      --run 'if [[ -z $WINE_X11_DPI && -n $DISPLAY ]]; then
        while read -r key value; do
          if [[ $key == Xft.dpi: ]]; then export WINE_X11_DPI="$value"; break; fi
        done < <(${xrdb}/bin/xrdb -query 2>/dev/null)
      fi'
    for program in ${wine}/bin/*; do
      if [ "$(readlink "$program")" = wine ]; then
        ln -sfn wine "$out/bin/$(basename "$program")"
      fi
    done
    launcher=share/applications/wine.desktop
    unlink "$out/$launcher"
    substitute "${wine}/$launcher" "$out/$launcher" \
      --replace-fail 'Exec=wine start' "Exec=$out/bin/wine start" \
      --replace-fail 'MimeType=' 'MimeType=application/vnd.microsoft.portable-executable;application/x-msdownload;'

    # GIO 只在扩展名的候选类型中按内容匹配。保留 Windows 默认类型，让脚本能按 shebang 识别。
    mkdir -p "$out/share/mime/packages"
    cat > "$out/share/mime/packages/wine-launchers.xml" <<'EOF'
    <mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
      <mime-type type="text/x-shellscript"><glob pattern="*.exe" weight="45"/></mime-type>
      <mime-type type="text/x-python"><glob pattern="*.exe" weight="45"/></mime-type>
      <mime-type type="text/x-python3"><glob pattern="*.exe" weight="45"/></mime-type>
    </mime-info>
    EOF
  '';
  passthru = { inherit desktop tray; };
  inherit (wine) meta;
}
