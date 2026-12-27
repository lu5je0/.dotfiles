{ config, lib, ... }:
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
    systemd.services.oneplus6-power-key.environment.ONEPLUS6_HEADLESS = "1";
  };
}
