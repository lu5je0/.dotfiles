{
  inputs,
  pkgs,
  pkgsUnstable,
  ...
}:

let
  inherit
    (import ../common/packages.nix {
      inherit pkgs pkgsUnstable inputs;
    })
    commonPkgs
    commonSystemPackages
    commonUserPackages
    ;

  localPkgs = import ./pkgs { inherit pkgs inputs commonPkgs; };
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
