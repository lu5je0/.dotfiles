{ pkgs, ... }:

{
  programs.zsh = {
    enable = true;
    # zshrc 在插件加入 fpath 后统一初始化补全。
    enableGlobalCompInit = false;
    # 提示符由用户的 zshrc 设置，跳过系统默认的 prompt suse。
    promptInit = "";
  };
  users.users.lu5je0.shell = pkgs.zsh;
}
