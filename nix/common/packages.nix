{
  pkgs,
  pkgsUnstable,
  localPkgs,
  kittyTerminfo ? pkgs.kitty.terminfo,
}:

{
  # 保留 NixOS 原有的系统包 / 用户包归属；Darwin 将两组安装到系统环境。
  commonSystemPackages = with pkgs; [
    kittyTerminfo
    localPkgs.trzsz-go
    (python3.withPackages (pythonPackages: [ pythonPackages.requests ]))
    htop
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

  commonUserPackages = with pkgs; [
    localPkgs.q-trash
    localPkgs.tui-bridge
    localPkgs.neovim
    pkgsUnstable.pi-coding-agent
    bun
    nodejs
    openssl
    stylua
    zoxide
    nixd
    qrencode
    nixfmt
    nixfmt-tree
    imagemagick
    opencc
    luajit
    yazi
    fzf
    fastfetch
    wget
    gh
    cargo
    gnumake
    imagemagick
    rustc
    jq
    tree-sitter
  ];
}
