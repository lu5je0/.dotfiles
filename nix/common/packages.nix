platformPkgs:
args@{
  pkgs,
  pkgsUnstable,
  inputs,
}:

let
  commonPkgs = import ./pkgs { inherit pkgs inputs; };
in
{
  localPkgs = import platformPkgs (args // { inherit commonPkgs; });

  commonSystemPackages = with pkgs; [
    commonPkgs.trzsz-go
    kitty.terminfo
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
    commonPkgs.q-trash
    commonPkgs.tui-bridge
    commonPkgs.neovim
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
