{
  excludes,
  hour,
}:
{
  config,
  pkgs,
  ...
}:

let
  user = "lu5je0";
  home = config.users.users.${user}.home;
  host = config.networking.hostName;
  configFile = "/etc/q-restic/config.json";
  script = "${home}/.dotfiles/module/q-restic/q-restic.py";
in
{
  environment.etc."q-restic/config.json".text = builtins.toJSON {
    profiles.home = {
      sources = [ home ];
      repository = "sftp:${user}@192.168.1.10:/mnt/mg08/backups/restic/${host}";
      run_as = user;
      excludes = "/etc/q-restic/${host}-excludes.txt";
      inherit host;
      tag = "home";
      snapshot_tag = "home";
      mount_dir = "/tmp/restic-mnt";
      restore_dir = "${home}/restic-restore";
      keep = {
        hourly = 0;
        daily = 7;
        weekly = 4;
        monthly = 6;
        yearly = 0;
      };
    };
  };
  environment.etc."q-restic/${host}-excludes.txt".source = excludes;

  # 交互环境和 systemd 服务分别提供 restic。
  environment.systemPackages = [ pkgs.restic ];

  systemd.services.restic-home = {
    description = "restic 增量备份 home 到 NAS";

    path = [
      pkgs.restic
      pkgs.openssh
    ];
    # 通过 SFTP 写入 NAS，独立于 CIFS 自动挂载。
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];

    unitConfig.ConditionPathExists = script;
    serviceConfig = {
      Type = "oneshot";
      User = user;
      Group = config.users.users.${user}.group;
      ExecStart = "${pkgs.python3}/bin/python3 ${script} -c ${configFile} -p home backup";
      Nice = 10;
      IOSchedulingClass = "idle";
      NoNewPrivileges = true;
      ProtectHome = false;
      # 允许读取其他属主的私有文件，SSH 与缓存仍使用普通用户身份。
      AmbientCapabilities = [ "CAP_DAC_READ_SEARCH" ];
      CapabilityBoundingSet = [ "CAP_DAC_READ_SEARCH" ];
    };
  };

  systemd.timers.restic-home = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "*-*-* ${hour}:00:00";
      RandomizedDelaySec = "30min";
      Persistent = true;
    };
  };
}
