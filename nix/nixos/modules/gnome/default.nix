{
  config,
  localPkgs,
  pkgs,
  ...
}:

let
  shellExtensions = [
    pkgs.gnomeExtensions.gtk4-desktop-icons-ng-ding
    pkgs.gnomeExtensions.chinese-calendar
    localPkgs.glass-dock
    localPkgs.gradient-panel
    localPkgs.kimpanel
    localPkgs.show-desktop-corner
    localPkgs.stage-manager
    localPkgs.tilewindow
    localPkgs.tray-shelf
    localPkgs.window-decorations
  ];
in
{
  imports = [
    ./gvfs
    ./keybindings.nix
    ./nautilus.nix
    ./profile-applications
    ./remote-desktop.nix
    ./vicinae.nix
  ];

  nixpkgs.overlays = [
    (_final: prev: {
      gnome-shell = prev.gnome-shell.override {
        ibus = prev.callPackage ../../pkgs/ibus { };
      };
    })
  ];

  environment.systemPackages = shellExtensions ++ [
    pkgs.desktop-file-utils
    pkgs.gjs
    pkgs.gnome-tweaks
    # Qt6 应用（peazip 等）的 Adwaita 风格窗口装饰插件，配合下面的 QT_WAYLAND_DECORATION 使用
    pkgs.qadwaitadecorations-qt6
  ];

  # workaround: qt-wayland-decoration-shadow
  # 修复qt应用窗口阴影
  # https://github.com/FedoraQt/QAdwaitaDecorations/pull/89
  # qt.enable 把 QT_PLUGIN_PATH 指到各 profile 的 lib/qt-6/plugins，Qt 插件装进 profile 才被找到
  qt.enable = true;
  environment.sessionVariables.QT_WAYLAND_DECORATION = "qadwaitadecorations";

  services.displayManager.gdm = {
    enable = true;
    # 登录界面保持待机可用，禁止空闲自动睡眠；不影响用户会话的电源设置。
    autoSuspend = false;
  };

  # GDM 通过独立的 dconf profile 关闭登录界面的鼠标加速。
  programs.dconf.profiles.gdm.databases = [
    { settings."org/gnome/desktop/peripherals/mouse".accel-profile = "flat"; }
  ];

  services.desktopManager.gnome.enable = true;
  fonts.packages = [ pkgs.vista-fonts-chs ];

  # 服务中的其他进程被 OOM 终止时，不由 systemd 连带停止 Shell。
  systemd.user.services."org.gnome.Shell@" = {
    overrideStrategy = "asDropin";
    # 继承桌面会话的 PATH，避免默认服务 PATH 遮蔽系统与用户 profile 中的程序。
    enableDefaultPath = false;
    serviceConfig = {
      OOMPolicy = "continue";
      # 降低 GNOME Shell 被选为 OOM 目标的风险。
      OOMScoreAdjust = -1000;
    };
  };

  programs.dconf.profiles.user.databases = [
    {
      # 统一标题栏按钮，避免旧用户设置覆盖布局后隐藏按钮。
      locks = [ "/org/gnome/desktop/wm/preferences/button-layout" ];
      settings = {
        "org/gnome/desktop/interface" = {
          font-name = "Microsoft YaHei 11";
          document-font-name = "Microsoft YaHei 12";
          monospace-font-name = "JetBrainsMonoNL Nerd Font Mono 11";
          # GNOME 50 起默认关闭中键粘贴（primary selection），这里显式恢复
          gtk-enable-primary-paste = true;
        };
        "org/gnome/desktop/wm/preferences".button-layout = "appmenu:minimize,maximize,close";
        "org/gnome/shell" = {
          always-show-log-out = true;
          # 主机额外安装的扩展也加入默认启用列表。
          enabled-extensions = map (extension: extension.extensionUuid) (
            builtins.filter (package: package ? extensionUuid) config.environment.systemPackages
          );
        };
      };
    }
  ];
}
