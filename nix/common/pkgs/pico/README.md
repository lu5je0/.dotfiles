# pico

同一个包支持 x86_64 Linux 和 Apple Silicon macOS。Linux 附带 OpenSSH 和
Secret Service 命令行工具。Mac 保留原始应用签名，命令行入口与图形应用共用可执行文件。

## 安装

在 dotfiles 根目录运行。若 [release.json](release.json) 包含 `tag`，Nix 会从
[公开的 GitHub Releases](https://github.com/lu5je0/pico/releases) 下载对应平台的压缩包，
并核对锁定的 SHA-256。公开版本无需 GitHub 凭据。

```sh
nix build .#pico --no-link
nix profile add .#pico
```

若锁文件包含 `run`，构建前需要先导入旧版私有仓库 `lu5je0/paw-ssh` 的
Actions 产物。请确保 GitHub CLI 已登录并能访问该仓库。

```sh
python3 nix/common/pkgs/pico/fetch.py
```

两个来源都可以离线导入与锁文件匹配的本机压缩包。文件名为
`pico-linux-x86_64.tar.gz` 或 `pico-macos-aarch64.zip`。

```sh
python3 nix/common/pkgs/pico/fetch.py --local ~/Downloads
```

## 更新

公开桌面版本发布后，向 `--update` 传入版本号或对应的 `desktop-v` 标签。
脚本通过 curl 下载两个平台的归档和同名 `.sha256`，校验通过并导入 Nix store 后
才会替换锁文件。下面以桌面版 0.1.8 为例。

```sh
python3 nix/common/pkgs/pico/fetch.py --update 0.1.8
nix build .#pico --no-link
nix profile upgrade pico
```

将更新后的 `release.json` 随 dotfiles 同步。公开版本的其他设备可以直接升级。
如需锁定旧版私有构建，`--update` 仍接受私有仓库 master 分支上成功的
`desktop.yml` 运行 ID。Actions 产物有保留期限，过期后可以用 `--local` 导入备份。
