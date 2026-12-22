{
  lib,
  stdenvNoCC,
  appimageTools,
  asar,
  fetchurl,
  gnupatch,
}:

let
  sources = {
    x86_64-linux = {
      arch = "x86_64";
      hash = "sha256-OoBVUNgxfNhJCcogWlrTyVSbSZVc2sNbw1/4qRQZ77k=";
    };
    aarch64-linux = {
      arch = "arm64";
      hash = "sha256-PuA10Xig8LMXEwbYbRSzewMp0zwWGd2TYwz8WATaQBI=";
    };
  };
  source = sources.${stdenvNoCC.hostPlatform.system};
in
appimageTools.wrapAppImage (finalAttrs: {
  pname = "dsh-desktop";
  version = "2.0.29-next";

  src = fetchurl {
    url = "https://github.com/anywhere-labs/dsh-desktop/releases/download/v${finalAttrs.version}/DSH-NEXT-${finalAttrs.version}-${source.arch}.AppImage";
    inherit (source) hash;
  };

  contents = appimageTools.extract {
    inherit (finalAttrs) pname version src;
    postExtract = ''
      cd "$out/resources"
      ${asar}/bin/asar extract app.asar app
      # 还原上游单独分发的可执行文件及权限，Electron 直接加载展开的 app 目录。
      cp -a app.asar.unpacked/. app/
      mv app.asar app.asar.unpacked "$TMPDIR/"
      ${gnupatch}/bin/patch -d app -p1 --fuzz=0 < ${./linux-titlebar.patch}
    '';
  };

  extraInstallCommands = ''
    install -Dm644 ${finalAttrs.contents}/dsh-desktop-next.desktop \
      "$out/share/applications/dsh-desktop-next.desktop"
    substituteInPlace "$out/share/applications/dsh-desktop-next.desktop" \
      --replace-fail "Exec=AppRun" "Exec=$out/bin/${finalAttrs.pname}"
    cp -r ${finalAttrs.contents}/usr/share/icons "$out/share/"
  '';

  meta = {
    description = "DSH NEXT, a community desktop client for DeepSeek Harness";
    homepage = "https://github.com/anywhere-labs/dsh-desktop";
    license = lib.licenses.mit;
    mainProgram = finalAttrs.pname;
    platforms = builtins.attrNames sources;
  };
})
