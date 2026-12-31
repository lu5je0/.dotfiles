# pico

Linux x86_64 和 Apple Silicon macOS 直接构建根 flake 锁定的 pico 源码。两端的包定义与编译依赖由 pico 仓库维护。更新只需要在 dotfiles 根目录执行以下命令。

```sh
nix flake update pico
nix build .#pico --no-link --max-jobs 1 --cores 2
```

NixOS 桌面主机和 Apple Silicon Mac 随系统安装 pico。更新锁定后，按 [系统配置说明](../../../README.md) 重建对应主机。本机开发时可在 pico 仓库运行 `nix build .#pico-deps -o result-deps`，保留依赖的编译缓存。源码和发行版本号变化时可复用依赖。详细说明见 [pico 构建文档](https://github.com/lu5je0/pico/blob/master/desktop/README.md#构建)。
