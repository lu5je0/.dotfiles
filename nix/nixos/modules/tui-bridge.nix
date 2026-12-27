{ localPkgs, ... }:

{
  # Zsh 和 Neovim 共用包内的用户服务，首次连接时由套接字启动。
  systemd.packages = [ localPkgs.tui-bridge ];
  systemd.user.sockets.tui-bridge.wantedBy = [ "sockets.target" ];
}
