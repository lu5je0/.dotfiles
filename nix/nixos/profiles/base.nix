{ config, lib, ... }:

let
  home = config.users.users.lu5je0.home;
  locale = "zh_CN.UTF-8";
  useHuskarCache = config.networking.hostName != "huskar";
in
{
  imports = [
    ../../common/nix.nix
    ../packages.nix
    ../modules/nix-ld.nix
    ../modules/nh.nix
    ../modules/zsh.nix
    ../modules/tui-bridge.nix
    ../modules/oomd.nix
  ];

  nixpkgs.config.allowUnfree = true;
  nix.registry.nixpkgs-unstable.to = {
    type = "github";
    owner = "NixOS";
    repo = "nixpkgs";
    ref = "nixpkgs-unstable";
  };

  nix.settings = {
    # NixOS 已提供 cache.nixos.org，只追加额外缓存。
    substituters = [
      "https://nix-community.cachix.org"
    ];
    # 允许 nh 在探测成功后按次启用，默认不访问可能离线的局域网缓存。
    trusted-substituters = lib.optionals useHuskarCache [ "http://192.168.1.100:17500?priority=30" ];
    trusted-public-keys = [
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
    ]
    ++ lib.optionals useHuskarCache [ "huskar-1:/hAtuYEwzeOuSwvlOQGbWT4omIu18D1u64jg33LdXyg=" ];
  };

  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 14d";
    persistent = true;
  };

  nix.optimise.automatic = true;

  # 无桌面主机也需要 GPU 驱动，供离屏渲染或计算使用。
  hardware.graphics.enable = true;

  # zramSwap 负责生成 zram-generator 配置，修改后重启生效。
  zramSwap.enable = true;

  environment.sessionVariables = {
    NPM_CONFIG_PREFIX = "${home}/.local";
    # /etc/ssl/certs 没有按哈希命名的链接，需显式指定证书包。
    SSL_CERT_FILE = "/etc/ssl/certs/ca-bundle.crt";
    SSL_CERT_DIR = "/etc/ssl/certs";
  };

  environment.localBinInPath = true;

  time.timeZone = "Asia/Shanghai";
  i18n.defaultLocale = locale;
  i18n.extraLocaleSettings = {
    LC_ADDRESS = locale;
    LC_IDENTIFICATION = locale;
    LC_MEASUREMENT = locale;
    LC_MONETARY = locale;
    LC_NAME = locale;
    LC_NUMERIC = locale;
    LC_PAPER = locale;
    LC_TELEPHONE = locale;
    LC_TIME = locale;
  };

  users.groups.lu5je0.gid = 1000;
  users.users.lu5je0 = {
    isNormalUser = true;
    uid = 1000;
    group = "lu5je0";
    description = "lu5je0";
    extraGroups = [
      "docker"
      "networkmanager"
      "wheel"
    ];
  };

  services.envfs.enable = true;
  services.cron.enable = true;
  services.openssh.enable = true;
  virtualisation.docker.enable = true;
}
