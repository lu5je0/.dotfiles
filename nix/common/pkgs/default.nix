{ pkgs }:

{
  emby-ext-player = pkgs.callPackage ./emby-ext-player { };
  kitty = pkgs.callPackage ./kitty { };
  neovim = pkgs.callPackage ./neovim { };
  panel-stats = pkgs.callPackage ./panel-stats { };
  q-trash = pkgs.callPackage ./q-trash { };
  trzsz-go = pkgs.callPackage ./trzsz-go { };
  tui-bridge = pkgs.callPackage ./tui-bridge { };
}
