{
  pkgs ? import <nixpkgs> { },
}:
let
  inherit (pkgs) lib stdenv;
  linuxLibs = with pkgs; [
    fontconfig
    freetype
    libxkbcommon
    libxcb
    vulkan-loader
    wayland
  ];
in
pkgs.mkShell {
  nativeBuildInputs = [
    pkgs.pkg-config
    pkgs.rustfmt
  ]
  ++ lib.optionals stdenv.hostPlatform.isDarwin [ pkgs.rustPlatform.bindgenHook ];
  buildInputs = lib.optionals stdenv.hostPlatform.isLinux linuxLibs;
  LD_LIBRARY_PATH = lib.optionalString stdenv.hostPlatform.isLinux (lib.makeLibraryPath linuxLibs);
}
