{
  pkgs,
  pkgsUnstable,
  commonPkgs,
  kittyTerminfo ? pkgs.kitty.terminfo,
}:

{
  # 保留 NixOS 原有的系统包 / 用户包归属；Darwin 将两组安装到系统环境。
  commonSystemPackages = with pkgs; [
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
    commonPkgs.trzsz-go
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
    commonPkgs.q-trash
    commonPkgs.tui-bridge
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
    commonPkgs.neovim
    imagemagick
    pkgsUnstable.pi-coding-agent
    rustc
    jq
    tree-sitter
  ];
}
