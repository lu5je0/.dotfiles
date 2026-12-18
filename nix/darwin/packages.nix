{
  inputs,
  pkgs,
  pkgsUnstable,
  ...
}:

let
  commonPkgs = import ../common/pkgs { inherit pkgs inputs; };
  inherit (commonPkgs) kitty panel-stats;
  common = import ../common/packages.nix {
    inherit pkgs pkgsUnstable commonPkgs;
    kittyTerminfo = kitty.terminfo;
  };
  userPackages =
    common.userPackages
    ++ (with pkgs; [
      btop
      google-chrome
      kitty
      panel-stats
      # 在这里添加 Mac 专属的个人软件。
    ]);
in
{
  _module.args.localPackages = import ./pkgs { inherit pkgs inputs commonPkgs; };

  environment.systemPackages =
    common.systemPackages
    ++ userPackages
    ++ [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.gnused
    ];

  fonts.packages = [ pkgs.nerd-fonts.jetbrains-mono ];

  launchd.agents.panel-stats.serviceConfig = {
    ProgramArguments = [
      "${panel-stats}/bin/panel-stats"
      "--login"
    ];
    LimitLoadToSessionType = "Aqua";
    RunAtLoad = true;
  };
}
