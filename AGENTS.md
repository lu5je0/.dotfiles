# Dotfiles

个人 dotfiles 仓库，管理 shell、编辑器、终端与自动化环境配置。

## 目录结构
- `vim/`: Neovim 配置（有独立 `AGENTS.md`）
- `zsh/`, `zshrc`, `bashrc`: Shell 配置
- `ime/`: 输入法配置，fcitx5/Squirrel + Rime（有独立 `AGENTS.md`）
- `nix/`: NixOS / nix-darwin 配置与本地包定义（有独立 `AGENTS.md`）
- `scripts/`: 安装与环境初始化脚本（`setup.d/` 有独立 `AGENTS.md`）
- `skills/`: 本地 skills，清单见 `skills/INDEX.md`
- `module/`: 个人工具项目

## 开发
- 修改子目录前先读该目录的 `AGENTS.md`。
- 开发中优先跑改动涉及的测试，收尾时再跑全量。
- 查找 Nix 工具时先用 `command -v`、`readlink -f` 或 Nix 查询定位具体包。禁止用 `/nix/store/*/bin/...` 等跨整个 store 的 shell 通配符，zsh 展开时可能耗尽内存，管道末尾的 `head` 无法限制展开。

## 注释与文档
- 注释和 `AGENTS.md` 只记录当前行为、必要的设计原因和维护约束。随代码更新说明，删除废弃代码。历史由 Git 保存。

## 提交约定
- 默认用单行 `type(scope): 中文描述`。需要正文时只写必要原因。
