{
  inputs,
  pkgs,
  pkgsUnstable,
  ...
}:

let
  commonPkgs = import ../common/pkgs { inherit pkgs inputs; };
  localPkgs = import ./pkgs { inherit pkgs inputs commonPkgs; };
  inherit (localPkgs) kitty panel-stats;

  inherit
    (import ../common/packages.nix {
      inherit pkgs pkgsUnstable commonPkgs;
      kittyTerminfo = kitty.terminfo;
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
    ++ (with pkgs; [
      btop
      google-chrome
      kitty
      panel-stats
      # 在这里添加 Mac 专属的个人软件。
    ])
    ++ [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.gnused
    ];

  fonts.packages = [ pkgs.nerd-fonts.jetbrains-mono ];
}
