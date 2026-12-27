{
  lib,
  stdenv,
  pkg-config,
  wayland-scanner,
  wayland,
  dbus,
  libx11,
  callPackage,
  gitMinimal,
  python3,
  zlib,
  libiconv,
}:

let
  sourceRoot = ../../../../module/tui-bridge;
in
stdenv.mkDerivation {
  pname = "tui-bridge";
  version = lib.trim (builtins.readFile (sourceRoot + "/VERSION"));

  src = lib.fileset.toSource {
    root = sourceRoot;
    fileset =
      lib.fileset.difference
        (lib.fileset.unions [
          (sourceRoot + "/build.sh")
          (sourceRoot + "/VERSION")
          (sourceRoot + "/linux/systemd")
          (sourceRoot + "/tests/test-server.py")
          (sourceRoot + "/prompt/Makefile")
          (sourceRoot + "/prompt/test-highlight.cpp")
          (sourceRoot + "/prompt/LICENSE")
          (lib.fileset.fileFilter (
            file: file.hasExt "cc" || file.hasExt "c" || file.hasExt "h" || file.hasExt "m" || file.hasExt "xml"
          ) sourceRoot)
        ])
        (
          lib.fileset.unions [
            (lib.fileset.maybeMissing (sourceRoot + "/build"))
            (lib.fileset.maybeMissing (sourceRoot + "/linux/gen"))
            (lib.fileset.difference (sourceRoot + "/tests") (sourceRoot + "/tests/test-server.py"))
            (sourceRoot + "/win")
          ]
        );
  };

  nativeBuildInputs = lib.optionals stdenv.hostPlatform.isLinux [
    pkg-config
    wayland-scanner
  ];
  buildInputs = [
    (callPackage ./libgit2.nix { })
    zlib
  ]
  ++ lib.optionals stdenv.hostPlatform.isLinux [
    wayland
    dbus
    libx11
  ]
  ++ lib.optional stdenv.hostPlatform.isDarwin libiconv;
  env.TUI_BRIDGE_MANAGED = "1";
  nativeCheckInputs = [
    gitMinimal
    python3
  ];

  buildPhase = ''
    runHook preBuild
    bash ./build.sh
    runHook postBuild
  '';

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    test "$(build/tui-bridge --version)" = "$version"
    make -f prompt/Makefile check
    python3 tests/test-server.py "$PWD/build/tui-bridge"
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    install -Dm755 build/tui-bridge "$out/bin/tui-bridge"
    install -Dm644 prompt/LICENSE "$out/share/licenses/tui-bridge/LICENSE"
    ${lib.optionalString stdenv.hostPlatform.isLinux ''
      install -Dm644 linux/systemd/tui-bridge.socket "$out/lib/systemd/user/tui-bridge.socket"
      substitute linux/systemd/tui-bridge.service "$out/lib/systemd/user/tui-bridge.service" \
        --replace-fail "@bindir@" "$out/bin"
    ''}
    runHook postInstall
  '';

  meta = {
    description = "TUI 输入法、剪贴板和 Shell 提示符服务";
    mainProgram = "tui-bridge";
    platforms = lib.platforms.linux ++ lib.platforms.darwin;
  };
}
