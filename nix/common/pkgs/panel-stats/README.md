# Panel Stats

GNOME 顶栏与 macOS 菜单栏使用同一套双环和图表。外环为 CPU，内环为内存。
点击右上角工具按钮进入设置，改动即时保存。左上角返回监控页，图钉可固定面板并允许拖动。
在「通用」的「状态栏主题」中选择「深底」（默认）或「浅底」，调整双环底色和低负载配色。高负载警示色和弹窗外观保持不变。
两端使用 `$XDG_CONFIG_HOME/panel-stats.json`，默认路径为 `~/.config/panel-stats.json`。

- `shared/` 包含 SVG、图表、采样计算、进程排序和显示设置。
- `linux/` 包含 GNOME 扩展 `panel-stats@lu5je0`、系统传感器和进程管理。
- `darwin/` 包含 AppKit 应用，通过 JavaScriptCore 运行共用逻辑。无传感器读数时显示短横线。
  “结束”仅向当前用户的桌面应用请求正常退出，其他进程请在活动监视器中管理。

nix-darwin 将应用安装到 `/Applications/Nix Apps/Panel Stats.app`。默认登录时启动，可在设置页关闭。
通过用户 profile 单独安装时，首次从“应用程序”打开后由应用管理
`~/Library/LaunchAgents/com.lu5je0.panel-stats.plist`。用 `nix run .#panel-stats` 试用不会为临时 store 路径创建登录项。

在仓库根目录运行 `nix build .#panel-stats --no-link` 构建本机版本。在包目录运行测试。

```sh
node --test shared/stats.test.mjs linux/tests/linux.test.mjs darwin/model.test.mjs
python3 -B linux/tests/test_panel_monitor.py
```
