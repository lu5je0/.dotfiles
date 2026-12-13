{
  pkgs,
  pkgsUnstable,
  inputs,
}:

let
  commonPkgs = ../../common/pkgs;
in
{
  q-trash = pkgs.callPackage (commonPkgs + "/q-trash") { };
  tui-bridge = pkgs.callPackage (commonPkgs + "/tui-bridge") { };
  arcglyph = inputs.arcglyph.packages.${pkgs.stdenv.hostPlatform.system}.default;
  btop = pkgs.callPackage ./btop { };
  codex-desktop = pkgs.callPackage ./codex-desktop { flake = inputs.llm-agents; };
  window-decorations = pkgs.callPackage ./window-decorations { };
  emby-ext-player = pkgs.callPackage (commonPkgs + "/emby-ext-player") { };
  fcitx5-rime = pkgs.callPackage ./fcitx5-rime { };
  fcitx5-wetypex = pkgs.callPackage ./fcitx5-wetypex { flake = inputs.fcitx5-wetypex; };
  kitty = pkgs.callPackage (commonPkgs + "/kitty") { };
  mark-shot = pkgs.callPackage ./mark-shot { };
  mission-center = pkgsUnstable.callPackage ./mission-center { };
  open-orpheus = pkgs.callPackage ./open-orpheus { };
  panel-stats = pkgs.callPackage (commonPkgs + "/panel-stats") { };
  qoder = pkgs.callPackage ./qoder { };
  show-desktop-corner = pkgs.callPackage ./show-desktop-corner { };
  terminal-browser = pkgs.callPackage ./terminal-browser { };
  tilewindow = pkgs.callPackage ./tilewindow { };
  trzsz-go = pkgs.callPackage (commonPkgs + "/trzsz-go") { };
  wechat = pkgs.callPackage ./wechat { };
  wps = pkgs.callPackage ./wps { };
  yahei = pkgs.vista-fonts-chs;
}
