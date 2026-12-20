# Nix 配置

## 修改自有软件

对 Panel Stats、ArcGlyph 等有独立仓库的自有软件，优先遵循以下流程。不要在 dotfiles 里给这些软件打补丁。

1. 根据根目录 `flake.nix` 中的 input 确认仓库地址，在当前用户的 `~/Projects/` 下查找并复用对应仓库。若 `~/Projects/` 不存在，先创建该目录。若未找到对应仓库，用 `git clone` 将其克隆到 `~/Projects/<仓库名>`。修改源码和项目自身的打包定义前，先读该仓库的 `AGENTS.md`（如有）。
2. 在项目目录复用本地缓存增量编译，运行相关测试并实际验证改动。Panel Stats 和 ArcGlyph 使用 `nix develop -c cargo build --locked` 和 `nix develop -c cargo test --locked`。验证时运行本次编译的产物，默认的 `nix build` 会下载已发布版本。
3. 验证通过后，确认远端已有对应提交。Panel Stats 和 ArcGlyph 需要发布新版时，推送与 `Cargo.toml` 版本一致的 `vX.Y.Z` 标签，由 GitHub Actions 测试、打包并发布。下载 Release 产物并核对 `SHA256SUMS`，再更新并推送各项目的预编译版本和哈希（Panel Stats 用 `release.json`，ArcGlyph 用 `nix/package.nix`）。只改文档或工作流时保留现有发布版本。
4. 最后回到 dotfiles，只更新目标软件的版本锁定。若 `flake.nix` 显式指定了提交或标签，先更新该引用，再运行 `nix flake update <input名>`。核对 `flake.lock` 中的提交，并用 `nix build .#<包名> --no-link` 验证安装包。

## 包组织

- 主机专用包放在 `nixos/hosts/<主机名>/pkgs/<包名>/`，供 NixOS 主机共用的包可放在 `nixos/pkgs/`。
- 需要独立构建入口时，可由根 flake 引用主机包目录，包定义仍留在所属主机下。
- NixOS 和 Darwin 共用的本地包定义放在 `common/pkgs/<包名>/`。
- 跨平台包在 `common/pkgs/default.nix` 登记一次。Linux 和 Darwin 专属包分别在 `nixos/pkgs/default.nix` 和 `darwin/pkgs/default.nix` 登记。
- 各平台的 `pkgs/default.nix` 导入共用包并合并平台专属包。系统模块的 `localPkgs` 和根 flake 的 `packages` 使用完整包集合，无需另列导出清单。
- 包表达式用 `default.nix`；补丁、图标、升级脚本放同目录。
- 单包能通过 wrapper、补丁等解决的问题留在包内，系统级配置才放进对应平台目录。
- 包需要外部 flake 时，在根 `flake.nix` 登记 input，通过 `callPackage` 参数传入，包目录不自带 flake。

## 配置归属

- NixOS 与 Darwin 各自维护安装和导出入口，根 flake 提供独立构建入口；按实际复用需求组织共用定义。
- Darwin 通过 `common/packages.nix` 及自身清单安装软件，可用自己的 `pkgs.callPackage` 直接引用共用包定义，不导入 Linux 个人包导出清单。
- Darwin 的简单登录启动项集中放在 `darwin/modules/launchd.nix`，`darwin/packages.nix` 只负责包集合和安装清单。
- `common/packages.nix` 直接导入 `./pkgs`，通过 `commonPkgs` 引用两端共用的本地包。
  `nixos/packages.nix` 和 `darwin/packages.nix` 引入共用清单时传入 `pkgs`、`pkgsUnstable` 和 `inputs`，在各自清单中追加平台专属软件。
- 共用 Nix 设置放 `common/nix.nix`。
- Linux 额外缓存优先配置在 `nixos/profiles/base.nix`。
- 不进系统配置的包安装到用户 profile。
