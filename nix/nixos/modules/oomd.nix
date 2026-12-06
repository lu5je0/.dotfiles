{ config, lib, ... }:

{
  systemd.oomd.enable = false;

  services.earlyoom = {
    enable = true;
    extraArgs = lib.optionals config.services.desktopManager.gnome.enable [
      "--ignore"
      # earlyoom 匹配内核进程名，Nix 包装的进程名可能带点并被截断。
      (
        "^("
        + lib.concatStringsSep "|" [
          "gdm(-session-wor|-wayland-ses|-x-session)?"
          "[.]?gnome-shell(-wr|-cal?)?"
          "[.]?gnome-session(-[bcis]?)?"
          "[.]?gnome-keyring(-d?)?"
          "[.]?gnome-remote-de?"
          "[.]org[.]gnome[.](Shel|Scre)"
          "[.]?gsd-[a-z0-9-]+"
          "[.]?mutter(-x11-fram?)?"
          "Xwayland"
        ]
        + ")$"
      )
    ];
  };
}
