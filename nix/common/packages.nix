{
  pkgs,
  pkgsUnstable,
  kittyTerminfo ? pkgs.kitty.terminfo,
}:

{
  # 保留 NixOS 原有的系统包 / 用户包归属；Darwin 将两组安装到系统环境。
  systemPackages = with pkgs; [
    kittyTerminfo
    htop
    (python3.withPackages (pythonPackages: [ pythonPackages.requests ]))
    git
    uv
    p7zip
    zip
    pstree
    unzip
    nmap
    vim
    killall
    fd
    tmux
    (pkgs.callPackage ./pkgs/trzsz-go { })
    trzsz-ssh
    file
    cmake
    gcc
    tree
    ncdu
    eza
    dnsutils
    socat
    ripgrep
  ];

  userPackages = with pkgs; [
    (pkgs.callPackage ./pkgs/q-trash { })
    (pkgs.callPackage ./pkgs/tui-bridge { })
    bun
    nodejs
    openssl
    stylua
    zoxide
    nixd
    qrencode
    nixfmt
    nixfmt-tree
    opencc
    luajit
    yazi
    fzf
    fastfetch
    wget
    btop
    gh
    cargo
    gnumake
    (pkgs.callPackage ./pkgs/neovim { })
    imagemagick
    pkgsUnstable.pi-coding-agent
    rustc
    jq
    tree-sitter
  ];
}
