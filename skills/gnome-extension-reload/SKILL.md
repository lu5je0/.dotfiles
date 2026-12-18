---
name: gnome-extension-reload
description: 在 GNOME Shell 51 Wayland 中通过 D-Bus 免注销热更新本地扩展，保持用户设置的 unsafe-mode 状态。
---

# 热更新 GNOME 扩展

仅用于已启用、可同步重启的可信扩展。重启会重置运行状态。样式表、元数据、GSettings、原生组件变更或同名 GType 重注册需正常安装并重新登录。

先在扩展源码目录构建并测试。Panel Stats 在独立仓库中开发，在 dotfiles 根目录执行 `out=$(cd ~/Projects/panel-stats && nix develop -c bash linux/dev.sh)`，传入输出的扩展目录。

由用户管理 **unsafe-mode**。无论热更新成功、失败还是超时，都不要自动开启或关闭，也不要请求 sudo 密码。若已开启，直接执行热更新。若未开启，请用户按 `Alt+F2` 输入 `lg` 回车，在 **Flags** 中开启。开启期间同会话的其他程序也能执行 Shell 代码。

```sh
python3 skills/gnome-extension-reload/scripts/reload.py --wait "$out"
```

脚本最多等待 60 秒。收到 `OK` 后核验扩展处于 `ACTIVE`，更新仅本次会话有效。清理或恢复失败时停止重试，查看 `journalctl --user -b -o cat _COMM=gnome-shell`。
