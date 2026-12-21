{
  inputs,
  pkgs,
  pkgsUnstable,
  ...
}:

let
  packages = import ../common/packages.nix ./pkgs {
    inherit pkgs pkgsUnstable inputs;
  };
  inherit (packages) localPkgs commonSystemPackages commonUserPackages;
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
