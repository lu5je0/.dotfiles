{
  config,
  lib,
  pkgs,
  ...
}:

let
  desktop = config.services.graphical-desktop.enable;
in
{
  programs.nix-ld = {
    enable = true;
    # NixOS 已提供 C/C++ 运行库、OpenSSL、curl 和含 libuuid 的 util-linux。
    libraries =
      with pkgs;
      [
        dbus
        expat
        glib
        icu
        libunwind
        libusb1
        nspr
        nss
        libdrm
        libgbm
        libglvnd
        mesa
        vulkan-loader
      ]
      ++ lib.optionals desktop [
        alsa-lib
        at-spi2-core
        cairo
        cups
        fontconfig
        freetype
        gdk-pixbuf
        gtk3
        libnotify
        libpulseaudio
        libx11
        libxcb
        libxcomposite
        libxdamage
        libxext
        libxfixes
        libxi
        libxkbcommon
        libxrandr
        libxrender
        libxscrnsaver
        libxtst
        pango
        pipewire
        wayland
      ];
  };

  programs.appimage = {
    enable = true;
    # appimage-run 自带独立的 FHS 环境，默认会额外引入 GTK、X11 和音视频库。
    package = lib.mkIf (!desktop) (
      pkgs.appimage-run.override {
        appimageTools = pkgs.appimageTools // {
          defaultFhsEnvArgs = {
            targetPkgs = p: [
              p.which
              p.perl
              p.iana-etc
              p.krb5
            ];
            multiPkgs = _: map lib.getLib config.programs.nix-ld.libraries;
          };
        };
      }
    );
  };
}
