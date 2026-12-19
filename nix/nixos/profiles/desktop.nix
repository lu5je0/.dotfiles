{
  inputs,
  pkgs,
  localPackages,
  ...
}:

{
  imports = [
    inputs.arcglyph.nixosModules.default
    ../modules/desktop-icons
    ../modules/fcitx5.nix
    ../modules/gnome
    ../modules/keyd.nix
    ../pkgs/mission-center/module.nix
  ];

  programs.arcglyph = {
    enable = true;
    package = localPackages.arcglyph;
    autostart = true;
    users = [ "lu5je0" ];
  };

  programs.desktopIconOverrides = {
    "io.github.yucling.open-orpheus" = ../modules/desktop-icons/icons/netease-cloud-music.svg;
  };

  # GNOME 快捷键按需启动截图。仅初始化配置，让 Mark Shot 保留用户的其他偏好。
  systemd.user.tmpfiles.users.lu5je0.rules = [
    ''f %h/.config/mark-shot/config.json 0600 - - - {"desktop":{"autostart":false,"tray_enabled":true,"shortcuts_enabled":false}}''
  ];

  environment.systemPackages = with pkgs; [
    localPackages.kitty
    localPackages.mark-shot
    localPackages.panel-stats
    localPackages.quickrdp
    steam-run
    wl-clipboard
    xclip
  ];

  users.users.lu5je0.packages = with pkgs; [
    (google-chrome.override {
      # 分数缩放时按物理像素对齐，避免书签栏图标右侧被裁掉一列。
      commandLineArgs = "--enable-features=enable-pixel-canvas-recording";
    })
    telegram-desktop
    mpv
    wineWow64Packages.stable
    peazip
  ];

  services.xserver.xkb = {
    layout = "cn";
    variant = "";
  };

  fonts = {
    packages = with pkgs; [
      corefonts
      nerd-fonts.jetbrains-mono
      noto-fonts-cjk-sans
      noto-fonts-cjk-serif
      stix-two
      symbola
      vista-fonts
    ];
    fontconfig = {
      defaultFonts = {
        sansSerif = [ "Noto Sans CJK SC" ];
        serif = [ "Noto Serif CJK SC" ];
        monospace = [ "JetBrainsMonoNL Nerd Font Mono" ];
      };
      localConf = ''
        <?xml version="1.0"?>
        <!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
        <fontconfig>
          <alias>
            <family>Symbol</family>
            <prefer><family>Symbola</family></prefer>
          </alias>
          <alias>
            <family>Wingdings</family>
            <prefer><family>Symbola</family></prefer>
          </alias>
          <alias>
            <family>Wingdings 2</family>
            <prefer><family>Symbola</family></prefer>
          </alias>
          <alias>
            <family>Wingdings 3</family>
            <prefer><family>Symbola</family></prefer>
          </alias>
          <alias>
            <family>MT Extra</family>
            <prefer><family>STIX Two Math</family></prefer>
          </alias>
        </fontconfig>
      '';
    };
  };

  hardware.graphics.enable32Bit = true;
  hardware.i2c.enable = true;

  services.flatpak.enable = true;
  services.printing.enable = false;
  services.pulseaudio.enable = false;
  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;
  };

  programs.firefox.enable = false;
}
