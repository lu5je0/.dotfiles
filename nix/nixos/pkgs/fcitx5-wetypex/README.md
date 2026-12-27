# WeTypeX

根目录 `flake.nix` 通过 Git over SSH 读取私有仓库 `lu5je0/fcitx5-wetypex`，用 `rev` 固定提交。
请用有仓库读取权限的普通用户运行 Nix，首次构建前可用下面的命令检查 SSH 权限。

```sh
git ls-remote git@github.com:lu5je0/fcitx5-wetypex.git HEAD
```

包定义复用上游 `nix/package.nix`，依赖使用 dotfiles 的 Nixpkgs。
上游包从官方安装包生成运行时，分别校验安装包和解包目录的哈希。构建器无需 GitHub 凭据。

所有导入 `profiles/desktop.nix` 的 NixOS 主机默认安装 WeTypeX，Fcitx5 默认输入法列表包含 WeTypeX 和英文键盘，不默认安装 Rime。
Rime 作为可选包导出为 `.#fcitx-rime-ice`；需要时可自行加入 Fcitx5 addons 和输入法列表。

单独安装到用户 profile：

```sh
nix profile add path:$HOME/.dotfiles#fcitx5-wetypex
```

更新时，先把根目录 `flake.nix` 中 WeTypeX 的 `rev` 改为已推送的提交，再刷新锁文件并验证桌面包。

```sh
cd ~/.dotfiles
nix flake update fcitx5-wetypex
nix build --no-link .#fcitx5-wetypex
nh os switch
```

单独安装到用户 profile 时使用 `nix profile upgrade fcitx5-wetypex` 更新。
安装或升级后重启 Fcitx5；已有个人输入法列表时，以个人设置为准，可在列表中选择 WeTypeX。
