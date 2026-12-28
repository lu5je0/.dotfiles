{ pkgs, inputs }:

{
  emby-ext-player = pkgs.callPackage ./emby-ext-player { };
  kitty = pkgs.callPackage ./kitty { };
  neovim = pkgs.callPackage ./neovim { };
  panel-stats = pkgs.callPackage "${inputs.panel-stats}/prebuilt.nix" { };
  q-trash = pkgs.callPackage ./q-trash { };
  trzsz-go = pkgs.callPackage ./trzsz-go { };
  tui-bridge = pkgs.callPackage ./tui-bridge { };
}
// pkgs.lib.optionalAttrs (builtins.hasAttr pkgs.stdenv.hostPlatform.system inputs.pico.packages) {
  pico = pkgs.callPackage ./pico { flake = inputs.pico; };
}
