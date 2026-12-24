{ lib, pkgs, ... }:

{
  imports = [
    ./hardware-configuration.nix
    ./amdgpu-first-monitor.nix
    ./brightness.nix
    ./webhid.nix
    ./q-restic
  ];

  nixpkgs.overlays = lib.mkAfter [
    (_final: prev: {
      gnome-shell = prev.callPackage ./pkgs/gnome-shell { inherit (prev) gnome-shell; };
    })
  ];

  boot.loader.systemd-boot.enable = false;
  boot.loader.grub = {
    enable = true;
    efiSupport = true;
    device = "nodev";
    configurationLimit = 20;
    useOSProber = false;
  };
  boot.loader.efi = {
    canTouchEfiVariables = true;
    efiSysMountPoint = "/efi";
  };
  boot.kernelPackages = pkgs.linuxPackages_latest;

  # 铠侠系统盘已三次写入超时并重置控制器，先关闭 APST 排查低功耗唤醒问题。
  # NVMe 编号会随启动变化，按 PCI 地址和型号匹配，避免影响另一块 G2。
  # 恢复默认策略时删除此规则，重新部署并重启。
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="nvme", ATTR{address}=="0000:05:00.0", ATTR{model}=="KIOXIA-EXCERIA PLUS G3 SSD", ATTR{power/pm_qos_latency_tolerance_us}="0"
  '';

  # 阻止 NixOS 因 fsType = "ntfs" 而安装 ntfs-3g，从而提供 /run/current-system/sw/bin/mount.ntfs。
  # util-linux 的 `mount -t ntfs` 会优先使用 mount.<type> helper 而非内核模块，结果挂成 fuseblk。
  # 压掉后才能让 /mnt/d、/mnt/e 真正走内核里的 ntfs（NTFSPLUS）模块。
  boot.supportedFilesystems.ntfs = lib.mkForce false;

  fileSystems = {
    "/".options = [
      "compress=zstd:3"
      "ssd"
      "discard=async"
      "noatime"
    ];
    "/home".options = [
      "compress=zstd:3"
      "ssd"
      "discard=async"
      "noatime"
    ];
    "/nix".options = [
      "compress=zstd:3"
      "ssd"
      "discard=async"
      "noatime"
    ];
    "/.snapshots".options = [
      "compress=zstd:3"
      "ssd"
      "discard=async"
      "noatime"
    ];
    "/home/.snapshots".options = [
      "compress=zstd:3"
      "ssd"
      "discard=async"
      "noatime"
    ];
    # NTFS 驱动切换：fsType = "ntfs" 走内核新驱动（kernel 7.1+ 的 NTFS，原 NTFSPLUS，作者 Namjae Jeon，
    # 模块 ntfs.ko、mount type = ntfs）；改回 "ntfs3" 则走 Paragon 老驱动（模块 ntfs3.ko）。
    # 新驱动不认 ntfs3 的布尔 prealloc 选项；共有的 uid/gid/iocharset 可照常保留。
    # nocase：大小写不敏感，和 Windows 行为对齐，避免造出仅大小写不同的同名文件
    # （NTFS 本身大小写敏感，Windows Win32 API 却按不敏感处理，会产生 Explorer 看不见的“幽灵文件”）。
    # umask=0022 去掉默认映射权限中的组和其他用户写权限，满足 q-trash 的回收站目录检查。
    "/mnt/d" = {
      device = "/dev/disk/by-uuid/FC64FF6A64FF2654";
      fsType = "ntfs";
      options = [
        "nofail"
        "uid=1000"
        "gid=1000"
        "umask=0022"
        "iocharset=utf8"
        "nocase"
        "x-systemd.device-timeout=5s"
      ];
    };
    "/mnt/e" = {
      device = "/dev/disk/by-uuid/74F281FEF281C4B8";
      fsType = "ntfs";
      options = [
        "nofail"
        "uid=1000"
        "gid=1000"
        "umask=0022"
        "iocharset=utf8"
        "nocase"
        "x-systemd.device-timeout=5s"
      ];
    };
  };

  services.snapper = {
    snapshotInterval = "hourly";
    cleanupInterval = "1h";
    persistentTimer = true;
    configs.home = {
      SUBVOLUME = "/home";
      FSTYPE = "btrfs";
      ALLOW_USERS = [ "lu5je0" ];
      TIMELINE_CREATE = true;
      TIMELINE_CLEANUP = true;
      # 按有快照的小时和日期计数，保留最近 10 个小时和 7 个日期的恢复点。
      TIMELINE_LIMIT_HOURLY = 10;
      TIMELINE_LIMIT_DAILY = 7;
      TIMELINE_LIMIT_WEEKLY = 0;
      TIMELINE_LIMIT_MONTHLY = 0;
      TIMELINE_LIMIT_YEARLY = 0;
    };
  };

  # snapper/btrfs 图形管理（浏览、对比、恢复快照，scrub/balance）。
  # 必须进 systemPackages：polkit 只扫描 /run/current-system/sw/share/polkit-1，
  # 放进用户 profile 会让 pkexec 找不到 action 而无法提权。
  environment.systemPackages = [ pkgs.btrfs-assistant ];
  # /home/.snapshots 单独挂载，Browse/Restore 需要显式关联快照子卷和恢复目标。
  environment.etc."btrfs-assistant.conf".text = ''
    snapper = ${pkgs.snapper}/bin/snapper

    [Subvol-Mapping]
    home = "@home-snapshots,@home,f4037ed9-577a-4e48-a838-1a0ed6fd2eda"
  '';

  # ── 内核卡死自动重启 ──
  # 参考：系统卡死时不需要强制关机，配置好后 30s 自动复位。
  # btrfs COW 保证文件系统不会坏，最多丢最近 30 秒未保存数据。
  boot.kernel.sysctl = {
    # 启用全部 Magic SysRq 功能。
    # 即使键盘上没有 SysRq 键，也能通过 SSH 执行：
    #   echo b > /proc/sysrq-trigger   # 重启
    "kernel.sysrq" = 1;
    # 内核检测到 CPU 长时间无法调度（软锁）→ 主动内核崩溃（panic）
    "kernel.softlockup_panic" = 1;
    # panic 后等 10 秒自动重启，留时间给 panic notifier 刷存储缓存
    "kernel.panic" = 10;
  };
  # 硬件 watchdog（Intel TCO），驱动 iTCO_wdt 已在内核中加载。
  # watchdogd 每 10 秒"喂狗"一次；如果内核完全卡死无人喂狗，
  # 30 秒后硬件定时器超时，直接触发主板复位（比长按电源键温和）。
  services.watchdogd = {
    enable = true;
  };

  # CPU 固定高性能
  powerManagement.cpuFreqGovernor = "performance";
  # GNOME 用 mkDefault 打开 power-profiles-daemon，它在 multi-user.target 之后启动，
  # 会把 governor 改回 powersave、EPP 改回 balance_performance，覆盖掉上面的设置。
  # 代价：GNOME 设置里的「电源模式」开关消失
  services.power-profiles-daemon.enable = false;

  # 在 166.7% 缩放下，25 像素的 Adwaita 箭头边缘更清晰。
  programs.dconf.profiles.user.databases = [
    { settings."org/gnome/desktop/interface".cursor-size = lib.gvariant.mkInt32 25; }
  ];

  networking.hostName = "huskar";
  networking.networkmanager.enable = true;

  # wake on wlan
  networking.networkmanager.settings."connection-wowlan" = {
    match-device = "mac:08:9d:f4:38:5b:b2";
    "wifi.wake-on-wlan" = 8; # 仅由魔术包唤醒
  };

  services.harmonia.cache = {
    enable = true;
    signKeyPaths = [ "/var/lib/nix-cache/cache-private-key.pem" ];
    settings = {
      bind = "192.168.1.100:17500";
      priority = 30;
    };
  };
  # sockets.target 早于 Wi-Fi 获取地址，允许提前绑定指定的局域网 IP。
  systemd.sockets.harmonia.socketConfig.FreeBind = true;

  # 关闭 WiFi 省电。NM 侧默认是 "ignore"（不管 mac80211 PS），显式关掉；
  # iwlmvm 固件档位默认 2=balanced，改 1=active（modinfo: 1-active/2-balanced/3-low power），重启后生效
  networking.networkmanager.wifi.powersave = false;
  boot.extraModprobeConfig = "options iwlmvm power_scheme=1\n";

  # 关闭防火墙
  networking.firewall.enable = false;

  system.stateVersion = "26.05";
}
