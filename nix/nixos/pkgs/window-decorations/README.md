# 窗口圆角和阴影

GNOME Shell 51 扩展 `window-decorations@lu5je0` 的源码和测试在
`gnome/window-decorations@lu5je0/`。NixOS 的 GNOME 模块安装并默认启用该扩展。
扩展保留应用标题栏，不修改 GTK CSS。

## 按应用配置

`window-decorations apps` 列出窗口和应用标识。编辑
`~/.dotfiles/gnome/window-decorations@lu5je0/config.json` 后，已打开的窗口自动应用新规则。
扩展优先读取 dotfiles 中的配置。文件不存在时使用构建时打包的副本。
保存的规则无效时保留上一份有效规则，并在 GNOME Shell 日志中提示。

未最大化时按白名单生效。在 `rules` 中为需要装饰的应用添加 `match` 标识数组。
匹配忽略大小写和 `.desktop` 后缀。第一条匹配规则生效，包括禁用的规则。
Codex 在 Linux 上也使用 `chatgpt` 标识。`"*"` 会匹配任意应用，白名单中应使用具体标识。
最大化时所有应用窗口默认使用 12px 圆角和阴影。没有匹配规则或匹配规则已禁用时，最大化窗口使用 `defaults`，还原后移除效果。
真正全屏不会触发最大化规则。桌面图标、菜单、工具提示和弹出窗口不处理。

| 字段 | 含义 |
| --- | --- |
| `enabled` | 为 false 时停用该规则，最大化时改用默认值 |
| `corners` | 是否裁切圆角 |
| `radius` | 半径，0 至 50 的整数，单位为逻辑像素 |
| `smoothing` | 圆角平滑程度，0 为圆弧，1 接近方圆形 |
| `shadow` | 是否绘制插件阴影 |
| `shadowStrength` | 阴影强度，0 至 200 的整数，100 为标准值 |
| `maximized` | 最大化时是否保留圆角和阴影，默认开启 |
| `fullscreen` | 真正全屏时是否保留圆角，默认关闭 |

窗口有焦点时阴影较深。最大化时阴影向顶栏和 Dock 的预留区域淡出，限制在当前显示器内，不改变窗口尺寸或工作区。真正全屏时没有外阴影。
窗口纹理按实际显示缩放密度分配。关闭两种效果的窗口不分配插件纹理。

## 构建和测试

在仓库根目录执行以下命令。会话测试在临时 HOME 和独立 D-Bus 中运行。

```sh
nix build .#window-decorations --no-link
node gnome/window-decorations@lu5je0/tests/rules.test.mjs
bash gnome/window-decorations@lu5je0/tests/session.sh
```

自定义过启用列表的桌面，在安装并重新登录后用以下命令切换。避免同时运行多个圆角扩展。

```sh
gnome-extensions disable smooth-shell-corners@xks
gnome-extensions enable window-decorations@lu5je0
```
