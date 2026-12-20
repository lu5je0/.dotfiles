{
  inputs,
  pkgs,
  pkgsUnstable,
  ...
}:

let
  localPkgs = import ./pkgs { inherit pkgs inputs; };

  inherit
    (import ../common/packages.nix {
      inherit pkgs pkgsUnstable inputs;
    })
    commonSystemPackages
    commonUserPackages
    ;
in
{
  _module.args.localPkgs = localPkgs;

  environment.systemPackages =
    commonSystemPackages
    ++ commonUserPackages
    ++ [
      localPkgs.kitty
      localPkgs.panel-stats
      pkgs.btop
      pkgs.google-chrome
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.gnused
    ];

  fonts.packages = [ pkgs.nerd-fonts.jetbrains-mono ];
}
