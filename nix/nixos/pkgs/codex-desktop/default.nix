{ pkgs, flake }:

# 官方 Linux 桌面包由上游适配 NixOS，启动命令为 chatgpt。
# 安装：nix profile add path:~/.dotfiles#codex-desktop
# 更新：在仓库根目录执行 nix flake update llm-agents，再 nix profile upgrade codex-desktop
let
  upstream = flake.packages.${pkgs.stdenv.hostPlatform.system}.chatgpt;
in
upstream.overrideAttrs (old: {
  # 单独为 Codex 固定 Wayland，不依赖会话的 NIXOS_OZONE_WL。
  postInstall = (old.postInstall or "") + ''
    wrapProgram "$out/bin/chatgpt" --add-flags "--ozone-platform=wayland"
  '';
})
