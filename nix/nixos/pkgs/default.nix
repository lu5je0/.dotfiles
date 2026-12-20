{
  pkgs,
  pkgsUnstable,
  inputs,
}:

let
  commonPkgs = import ../../common/pkgs { inherit pkgs inputs; };
in
commonPkgs
// {
  arcglyph = inputs.arcglyph.packages.${pkgs.stdenv.hostPlatform.system}.default;
  btop = pkgs.callPackage ./btop { };
  codex-desktop = pkgs.callPackage ./codex-desktop { flake = inputs.llm-agents; };
  dash-to-dock = pkgs.callPackage ./dash-to-dock { };
  fcitx-rime-ice = pkgs.callPackage ./fcitx-rime-ice { };
  fcitx5-wetypex = pkgs.callPackage ./fcitx5-wetypex { flake = inputs.fcitx5-wetypex; };
  ibus = pkgs.callPackage ./ibus { };
  kimpanel = pkgs.callPackage ./kimpanel { };
  mark-shot = pkgs.callPackage ./mark-shot { };
  mission-center = pkgsUnstable.callPackage ./mission-center { };
  open-orpheus = pkgs.callPackage ./open-orpheus { };
  qoder = pkgs.callPackage ./qoder { };
  quickrdp = pkgs.callPackage ./quickrdp { };
  show-desktop-corner = pkgs.callPackage ./show-desktop-corner { };
  terminal-browser = pkgs.callPackage ./terminal-browser { };
  tilewindow = pkgs.callPackage ./tilewindow { };
  tray-shelf = pkgs.callPackage ./tray-shelf { };
  wechat = pkgs.callPackage ./wechat { };
  window-decorations = pkgs.callPackage ./window-decorations { };
  wine = pkgs.callPackage ./wine { };
  wps = pkgs.callPackage ./wps { };
  yahei = pkgs.vista-fonts-chs;
}
