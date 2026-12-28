{
  lib,
  stdenv,
  stdenvNoCC,
  fetchurl,
  requireFile,
  autoPatchelfHook,
  makeWrapper,
  unzip,
  fontconfig,
  freetype,
  libxcb,
  libxkbcommon,
  libsecret,
  openssh,
  vulkan-loader,
  wayland,
  xdg-utils,
}:

let
  release = builtins.fromJSON (builtins.readFile ./release.json);
  system = stdenv.hostPlatform.system;
  linux = stdenv.hostPlatform.isLinux;
  archive = release.artifacts.${system} or (throw "pico 不支持 ${system}");
  # GPUI 动态加载 Wayland 与 Vulkan。写进 ELF 的运行路径，避免修改子终端的 LD_LIBRARY_PATH。
  libraries = [
    fontconfig
    freetype
    libxcb
    libxkbcommon
    vulkan-loader
    wayland
  ];
in
stdenvNoCC.mkDerivation {
  pname = "pico";
  inherit (release) version;

  # 已锁定的私有 Actions 构建仍通过 requireFile 离线导入。
  src =
    if release ? tag then
      assert release.tag == "desktop-v${release.version}";
      fetchurl {
        inherit (archive) name sha256;
        url = "https://github.com/lu5je0/pico/releases/download/${release.tag}/${archive.name}";
      }
    else
      requireFile {
        inherit (archive) name sha256;
        message = ''
          请先运行 python3 ~/.dotfiles/nix/common/pkgs/pico/fetch.py 导入 ${archive.name}。
          如果 Actions 产物已过期，可用 --local 指定包含同一份压缩包的目录。
        '';
      };
  sourceRoot = if linux then "pico-linux-x86_64" else ".";
  nativeBuildInputs =
    if linux then
      [
        autoPatchelfHook
        makeWrapper
      ]
    else
      [ unzip ];
  buildInputs = lib.optionals linux (libraries ++ [ stdenv.cc.cc.lib ]);
  runtimeDependencies = lib.optionals linux (map lib.getLib libraries);
  dontBuild = true;
  dontStrip = true;
  # macOS 应用已经签名，不再改写可执行文件或资源。
  dontFixup = !linux;

  installPhase =
    if linux then
      ''
        runHook preInstall
        install -Dm755 bin/pico "$out/bin/pico"
        cp -R share "$out/"
        substituteInPlace "$out/share/applications/io.pico.desktop.desktop" \
          --replace-fail 'Exec=pico' "Exec=$out/bin/pico"
        runHook postInstall
      ''
    else
      ''
        runHook preInstall
        mkdir -p "$out/Applications" "$out/bin"
        cp -R pico.app "$out/Applications/"
        test -x "$out/Applications/pico.app/Contents/MacOS/pico"
        ln -s ../Applications/pico.app/Contents/MacOS/pico "$out/bin/pico"
        runHook postInstall
      '';

  postFixup = lib.optionalString linux ''
    wrapProgram "$out/bin/pico" --prefix PATH : "${
      lib.makeBinPath [
        openssh
        libsecret
        xdg-utils
      ]
    }"
  '';

  meta = {
    description = "Native terminal and SSH client with shared persistent sessions";
    mainProgram = "pico";
    license = lib.licenses.unfree;
    platforms = [
      "x86_64-linux"
      "aarch64-darwin"
    ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
