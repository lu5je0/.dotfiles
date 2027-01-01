{
  pkgs,
  pkgsUnstable,
  inputs,
  commonPkgs ? import ../../common/pkgs { inherit pkgs inputs; },
}:

commonPkgs
// {
  btop = pkgs.callPackage ./btop { };
  codex-desktop = pkgs.callPackage ./codex-desktop { flake = inputs.llm-agents; };
  dsh-desktop = pkgs.callPackage ./dsh-desktop { };
  fcitx-rime-ice = pkgs.callPackage ./fcitx-rime-ice { };
  fcitx5-wetypex = pkgs.callPackage ./fcitx5-wetypex { flake = inputs.fcitx5-wetypex; };
  glass-dock = pkgs.callPackage ./glass-dock { };
  gnome-remote-desktop = pkgs.callPackage ./gnome-remote-desktop { };
  gradient-panel = pkgs.callPackage ./gradient-panel { };
  ibus = pkgs.callPackage ./ibus { };
  kimpanel = pkgs.callPackage ./kimpanel { };
  mark-shot = pkgs.callPackage ./mark-shot { };
  mission-center = pkgs.callPackage ./mission-center { };
  open-orpheus = pkgs.callPackage ./open-orpheus { };
  qoder = pkgs.callPackage ./qoder { };
  quickrdp = pkgs.callPackage ./quickrdp { };
  show-desktop-corner = pkgs.callPackage ./show-desktop-corner { };
  stage-manager = pkgs.callPackage ./stage-manager { };
  terminal-browser = pkgs.callPackage ./terminal-browser { };
  tilewindow = pkgs.callPackage ./tilewindow { };
  tray-shelf = pkgs.callPackage ./tray-shelf { };
  wechat = pkgs.callPackage ./wechat { };
  window-decorations = pkgs.callPackage ./window-decorations { };
  wine = pkgs.callPackage ./wine { };
  wps = pkgs.callPackage ./wps { };
  yahei = pkgs.vista-fonts-chs;
}
// pkgs.lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "x86_64-linux") {
  arcglyph = inputs.arcglyph.packages.x86_64-linux.prebuilt;
}
