---
name: gnome-extension-reload
description: 在 GNOME Shell 51 Wayland 下通过 Looking Glass 免注销试用本地扩展的 JavaScript 改动。
---

# 热更新 GNOME 扩展

扩展须可信、已启用且能同步重启。重启会重置运行状态。涉及样式表、元数据、GSettings、原生组件或同名 GType 重注册时，正常安装并重新登录。

每次改完并测试后，在 dotfiles 根目录重新生成指令，按需替换扩展路径。

```sh
out=$(nix build .#panel-stats --no-link --print-out-paths)
python3 skills/gnome-extension-reload/scripts/prepare.py "$out/share/gnome-shell/extensions/panel-stats@lu5je0"
```

将输出原样放进单行代码块。让用户按 `Alt+F2`，输入 `lg` 回车，在 **Evaluator** 粘贴执行。看到 `OK` 后按 `Esc` 验证改动。

执行后仅本次会话生效。清理或恢复失败时停止重试，查看 `journalctl --user -b -o cat _COMM=gnome-shell`。
