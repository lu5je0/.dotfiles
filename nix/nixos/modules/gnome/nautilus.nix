{
  lib,
  localPkgs,
  pkgs,
  ...
}:

let
  hasPico = localPkgs ? pico;
in
{
  services.desktopManager.gnome.sessionPath = [ (pkgs.callPackage ./nautilus-my-computer { }) ];

  programs.nautilus-open-any-terminal = lib.mkIf hasPico {
    enable = true;
    terminal = "custom";
  };

  programs.dconf.profiles.user.databases = [
    { settings."io/github/yannmasoch/nautilus-my-computer".start-on-disks = true; }
  ]
  ++ lib.optional hasPico {
    # 扩展将选中的文件夹设为工作目录，pico 启动时直接继承。
    lockAll = true;
    settings."com/github/stunkymonkey/nautilus-open-any-terminal".custom-local-command =
      lib.getExe localPkgs.pico;
  };
}
