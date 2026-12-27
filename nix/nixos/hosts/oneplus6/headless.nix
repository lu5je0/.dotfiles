{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.hardware.oneplus6-headless;
in
{
  options.hardware.oneplus6-headless = {
    enable = lib.mkEnableOption "booting the OnePlus 6 without starting GDM";
    screenBlankTimeout = lib.mkOption {
      type = lib.types.ints.between 1 3600;
      default = 30;
      description = "Seconds of local console inactivity before blanking the panel.";
    };
  };

  config = lib.mkIf cfg.enable {
    # 保留 GNOME 和 PipeWire，按需启动 display-manager 即可使用桌面。
    systemd.defaultUnit = lib.mkForce "multi-user.target";
    boot.kernelParams = [ "consoleblank=${toString cfg.screenBlankTimeout}" ];

    # keyd 的精确 ID 只匹配手机 GPIO 音量键，外接键盘和耳机不参与桌面切换。
    services.keyd.keyboards.oneplus6-volume = {
      ids = [ "0001:0001:299195d5" ];
      settings = {
        global = {
          chord_timeout = 200;
          chord_hold_timeout = 3000;
        };
        main."volumeup+volumedown" =
          "command(${pkgs.systemd}/bin/systemctl --no-block start oneplus6-toggle-desktop.service)";
      };
    };

    systemd.services.oneplus6-toggle-desktop = {
      description = "Toggle the OnePlus 6 graphical session";
      path = [ pkgs.systemd ];
      serviceConfig.Type = "oneshot";
      script = ''
        case "$(systemctl show display-manager.service -p ActiveState --value)" in
          inactive|failed) systemctl start display-manager.service ;;
          active) systemctl stop display-manager.service ;;
        esac
      '';
    };

    systemd.services.oneplus6-power-key = {
      environment.ONEPLUS6_HEADLESS = "1";
      # 服务重启时旧句柄关闭也可能唤醒面板。只修正已经处于熄屏状态的文本终端。
      postStart = ''
        if ! systemctl is-active --quiet display-manager.service &&
           [ "$(TERM=linux setterm --blank </dev/tty0)" -gt 0 ] &&
           ${pkgs.gnugrep}/bin/grep -qx On /sys/class/drm/card*-DSI*/dpms; then
          echo 4 > /sys/class/graphics/fb0/blank
        fi
      '';

      # MSM 在最后一个 DRM 客户端退出时恢复帧缓冲，可能点亮已熄灭的面板。
      # 只持有 render 节点，不占用 DRM master。即使渲染设备不可用也保留电源键。
      serviceConfig.OpenFile = "/dev/dri/by-path/platform-ae01000.display-controller-render:op6-render:read-only,graceful";
    };

    # GDM 退出后释放触屏独占和旧渲染句柄，让内核先恢复文本控制台。
    systemd.services.display-manager.postStop = lib.mkAfter ''
      ${pkgs.systemd}/bin/systemctl --no-block try-restart oneplus6-power-key.service
    '';
  };
}
