{
  lib,
  pkgs,
  pkgsUnstable,
  ...
}:

let
  steam = import ./pkgs/steam { inherit pkgs; };
in
{
  imports = [ ./gnome-xwayland-scaling ];

  # 让 Wine/Proton 可以使用内核提供的 Windows 线程同步机制。
  boot.kernelModules = [ "ntsync" ];

  hardware.xpadneo.enable = true;

  # 可选：让 xpadneo 使用两次震动写入之间等待 20 ms 的发送方式。
  # boot.extraModprobeConfig = ''
  #   options hid_xpadneo force_disable_hogp=1
  # '';

  # 可选：禁用 Intel AX211 蓝牙 USB 设备的自动休眠。
  # services.udev.extraRules = ''
  #   ACTION=="add|bind", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="8087", ATTR{idProduct}=="0033", ATTR{power/control}="on"
  # '';

  # Steam 标题栏会继承 Mutter 设置的 X11 根窗口箭头，两端需加载同一套光标。
  environment.sessionVariables.XCURSOR_PATH = lib.mkAfter [ steam.cursorPath ];

  programs.steam = {
    enable = true;
    package = steam.package;
    extraCompatPackages = [ pkgsUnstable.proton-ge-bin ];
    # workaround: steam-fhs-cursor-theme
    # Steam FHS needs the cursor theme to avoid a tiny fallback cursor: https://github.com/ValveSoftware/steam-for-linux/issues/12092
    extraPackages = [ pkgs.adwaita-icon-theme ];
    gamescopeSession = {
      enable = true;
    };
  };

  environment.systemPackages = with pkgs; [
    lutris
  ];
}
