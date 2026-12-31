{ localPkgs, pkgs, ... }:

{
  # Zsh 和 Neovim 共用包内的用户服务，首次连接时由套接字启动。
  systemd.packages = [ localPkgs.tui-bridge ];
  systemd.user.sockets.tui-bridge.wantedBy = [ "sockets.target" ];

  # 注销时释放旧的显示连接，保留套接字供 SSH 和 Zsh 按需启动。
  systemd.user.services.tui-bridge = {
    overrideStrategy = "asDropin";
    enableDefaultPath = false;
    partOf = [ "graphical-session.target" ];
  };

  # GNOME 已将新会话的 DISPLAY、WAYLAND_DISPLAY 和 XAUTHORITY 导入用户管理器。
  # 只重启登录前已被唤起的实例，未使用时仍由套接字按需启动。
  systemd.user.services.tui-bridge-session = {
    description = "Refresh the TUI Bridge graphical session environment";
    wantedBy = [ "graphical-session.target" ];
    after = [ "graphical-session.target" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.systemd}/bin/systemctl --user try-restart tui-bridge.service";
    };
  };
}
