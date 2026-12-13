{
  inputs,
  pkgs,
  pkgsUnstable,
  ...
}:

let
  inherit (import ./pkgs { inherit pkgs inputs; }) kitty panel-stats;
  common = import ../common/packages.nix {
    inherit pkgs pkgsUnstable;
    kittyTerminfo = kitty.terminfo;
  };
  userPackages =
    common.userPackages
    ++ (with pkgs; [
      google-chrome
      kitty
      panel-stats
      # 在这里添加 Mac 专属的个人软件。
    ]);
in
{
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
