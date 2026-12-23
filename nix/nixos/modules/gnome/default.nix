{
  config,
  lib,
  localPkgs,
  pkgs,
  ...
}:

let
  shellExtensions = [
    pkgs.gnomeExtensions.gtk4-desktop-icons-ng-ding
    pkgs.gnomeExtensions.transparent-top-bar-adjustable-transparency
    pkgs.gnomeExtensions.chinese-calendar
    localPkgs.dash-to-dock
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
    ./vicinae.nix
    ../../pkgs/window-decorations/module.nix
  ];

  nixpkgs.overlays = [
    (_final: prev: {
      # GDM 51.2 的远程登录需要 GNOME Remote Desktop 51.1 提供的授权规则。
      gnome-remote-desktop =
        if prev.gnome-remote-desktop.version == "51.0" then
          prev.gnome-remote-desktop.overrideAttrs (
            final: _old: {
              version = "51.1";
              src = prev.fetchurl {
                url = "https://download.gnome.org/sources/gnome-remote-desktop/51/gnome-remote-desktop-${final.version}.tar.xz";
                hash = "sha256-PxRElIGEWQ6Xd+XjLahZf+16CFAfYwFVh7TboeUj+9U=";
              };
            }
          )
        else
          prev.gnome-remote-desktop;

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

  services.gnome.gnome-remote-desktop.enable = true;
  systemd.user.services.gnome-remote-desktop = {
    enable = true;
    wantedBy = [ "gnome-session.target" ];
  };

  # workaround: gnome-remote-desktop-settings-entry
  # GNOME 50 的设置仅在 system unit 状态为 enabled/disabled 时显示「远程桌面」入口，
  # NixOS 默认给的是 linked，补 wantedBy 让它变成 enabled
  systemd.services.gnome-remote-desktop.wantedBy = [ "graphical.target" ];

  # workaround: gnome-remote-login-pkexec-path
  # 「远程登录」开关由 configuration daemon 提权配置，而它的 PATH 里没有
  # /run/wrappers/bin（pkexec 所在），会报 Failed to execute child process "pkexec"
  systemd.services.gnome-remote-desktop-configuration.environment = {
    PATH = lib.mkForce "/run/wrappers/bin";
    SHELL = "/run/current-system/sw/bin/bash";
  };

  programs.dconf.profiles.user.databases = [
    {
      # 统一标题栏按钮，避免旧用户设置覆盖布局后隐藏按钮。
      locks = [ "/org/gnome/desktop/wm/preferences/button-layout" ];
      settings = {
        # 桌面共享默认创建虚拟屏幕，实体显示器关闭或断开时仍可连接。
        "org/gnome/desktop/remote-desktop/rdp".screen-share-mode = "extend";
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
