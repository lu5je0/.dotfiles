# KWin TileWindow Script

KDE Wayland 下的窗口管理脚本，等同于 Windows 下的 AHK 窗口管理功能。

## 重载脚本

修改 `contents/code/main.js` 或 `wm/layout.jsonc` 后执行（会同步布局配置到 kwinrc 并重载脚本）：

```bash
bash ~/.dotfiles/kwin/reload.sh
```

reload.sh 做的事：`wm/layout.jsonc` 同步进 kwinrc `[Script-tilewindow]` 的 `wm_layout_json`，
本机短主机名写进同组的 `wm_host_name`（脚本用它匹配规则里的 `host`）→
`kpackagetool6 --upgrade` → qdbus 卸载/加载/启动脚本 → 启用插件。

## 快捷键

| 快捷键 | 功能 |
|--------|------|
| Ctrl+Meta+H | 贴左半屏（自动交换占位窗口） |
| Ctrl+Meta+L | 贴右半屏（同上） |
| Ctrl+Meta+I | center_i 布局（大） |
| Ctrl+Meta+J | center_j 布局（小） |
| Ctrl+Meta+K | 最大化 |
| Alt+M | 最小化当前窗口 |
| Ctrl+Meta+O | 保留焦点窗口，最小化当前虚拟桌面内同一屏幕上的其他普通窗口。该屏只剩上次保留的窗口时，再按还原由快捷键最小化的窗口 |
| Ctrl+Meta+T | 切换置顶 |
| Ctrl+Meta+W | 输出窗口信息到 journal |
| Ctrl+Meta+N/P | 将当前窗口移到下一个/上一个虚拟桌面并跟随（循环） |
| Ctrl+Meta+Left/Right | 循环切换左右虚拟桌面 |

## 布局配置（wm/layout.jsonc）

hammerspoon/kwin/gnome 共用的统一配置（JSONC，支持 `//` 与 `/* */` 注释）。kwin 脚本无文件 IO 能力（QJSEngine 只暴露
readConfig/callDBus 等，没有 XMLHttpRequest/readFile），所以由 `reload.sh` 把
`wm/layout.jsonc` 剥注释后整段同步进 kwinrc `[Script-tilewindow]` 的 `wm_layout_json` key，
脚本每次按键通过 `readConfig` 读取并解析。改配置后需跑一次 `reload.sh`。

`rules` 先按 os 分类，`rules[<os>]` 是该系统专属规则、`rules.common` 是所有系统共用的兜底：

```json
{
    "rules": {
        "linux": [
            { "wm": "kwin", "app": "kitty", "size": { "center_j": { "w": 1113, "h": 945 } } }
        ],
        "common": [
            { "size": { "center_i": { "w": { "ratio": 0.6875 } } } }
        ]
    },
    "side": { "width": 1139, "height": 1218 }
}
```

- 匹配：先 `rules[<os>]` 再 `rules.common`，各组内从前往后，取第一条「字段全匹配且 size 提供该 mode」的规则；
  每条规则由 `wm` / `app` / `screen` / `host` 四个可选字段 + `size` 组成，字段缺省即通配
- 本端 `os` 固定为 `linux`、`wm` 固定为 `kwin`、`screen` 固定为 `default`，
  `app` 可为字符串或数组。仅 `app` 忽略大小写，按完整的 `resourceClass` 值匹配
- 兼容旧的扁平数组写法（`"rules": [ ... ]` 仍可解析，全量当成本系统规则）
- `host` 按本机短主机名匹配（可为字符串或数组），值来自 reload.sh 写入的 `wm_host_name`，
  用于同一份配置在不同机器上用不同尺寸
- 尺寸：`w/h` 为数字（绝对像素）或 `{ratio, offset}`（`max*ratio+offset`）；
  可选 `x/y` 为 `{align, offset}`（align: left/center/right/top/bottom，缺省 center），
  不写 `x/y` 时自动居中；坐标相对 workArea（已排除任务栏）
- 规则可用 `grid` 指定单格 `width/height` 和固定 `base_width/base_height`。每档填整数 `cols/rows`，
  宽高按「固定尺寸 + 格数 × 单格尺寸」向上取整。`x.offset` 和 `y.offset` 只调位置。
- `side` 给左右贴边用；`width`/`height` 是上限，实际会夹到 workArea（宽 ≤ 半屏、高 ≤ workArea 高）
- `main.js` 里的 `layoutConfig` 仅作读不到文件时的内置兜底
