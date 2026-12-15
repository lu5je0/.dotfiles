# GNOME 配置

## 应用启动项同步

- `nix-profile-applications.service` 在登录和个人 Nix profile 切换时，将个人 profile 的启动项同步到
  `~/.local/share/applications`，并将可解析的图标名改为绝对路径；保留用户自行修改的启动项。
  系统及 NixOS 声明式用户包的启动项由 GNOME 直接读取。
- GNOME 设置侧栏只读取主题图标名，带 `X-GNOME-Settings-Panel` 分类的启动项保留原图标名。
- `nix/nixos/modules/gnome/profile-applications/` 管理同步；同一 generation 再次执行时也会恢复缺失的托管启动项。
- 生成的入口通过状态目录中的固定 `launch.js` 调用 GIO，启动命令及右键动作读取 `launchers/` 中的当前原启动项。
  首次启用后需注销重登以刷新已缓存的旧入口；后续升级无需因启动命令变化而重登。
- 同步测试：`python3 -m unittest discover -s nix/tests -p test_profile_applications.py`；MIME 集成测试需要
  `update-desktop-database` 和 `gio` 在 PATH 中，或用 `UPDATE_DESKTOP_DATABASE` 指定前者路径；启动集成测试还需要 `gjs`。

## 扩展热更新

GNOME 51 下临时试用已启用扩展的 JavaScript 改动，参见仓库的 `gnome-extension-reload` 技能。
该方法只替换本次会话中的扩展实例。样式、元数据、GSettings 和持久安装仍按各扩展的部署方式处理。

## Panel Stats

`nix/common/pkgs/panel-stats/linux/panel-stats@lu5je0/` 由跨平台包 `panel-stats` 打包，GNOME 模块安装并默认启用。
构建时将 `extension.ts` 和共享逻辑打包为 `extension.js`，复制 `shared/icons`。热更新使用构建产物中的扩展目录。
顶栏用 16px 双环显示使用率，外圈 CPU（蓝）、内圈内存（绿），每秒刷新一次。
两圈独立变色，使用率达到 60%、75%、90% 时依次变为黄、橙、红。
读数变化时，弧长和颜色同步缓出过渡 250 ms。小幅变化减少重绘，尊重系统的减少动态效果设置。
右上角工具按钮切换到独立设置页，左上角返回监控页。每次打开弹窗都从监控页开始。
可单独开关 CPU、内存、网络、磁盘、GPU、风扇和进程列表。显示设置保存在
`$XDG_CONFIG_HOME/panel-stats.json`。关闭卡片停止额外采样，顶栏仍每秒读取 CPU 和内存占用。
固定后可拖动顶部横条或监控卡片移动面板。取消固定或关闭后再打开，面板回到顶栏图标下方。
点击卡片查看详情，左上角返回。详情图可选 1 分钟、5 分钟和 1 小时。
CPU 和内存详情复用总览进程行，分别按 CPU 和 RSS 降序显示前 8 项，隐藏搜索和排序控件。进程开关只控制总览。
CPU 详情按需读取型号和 hwmon 核心电压，内存详情从 udev 读取内存类型与速率。缺失的硬件字段省略。
收起或进入设置时，扩展每 5 秒读取已启用的全局网速、GPU 使用率和磁盘总读写，展开或固定监控面板后各项每秒刷新。
CPU 和内存复用双环读数，与上述三项一起保留最近一小时的趋势。其余曲线仅在对应页面展开期间积累。
网络详情默认进入连接信息页。进程流量页使用 Mission Center 已配置的 NetHogs 同时统计 TCP 和 UDP，离开该页即停止。
连接信息页读取无线和有线协商速率。磁盘详情按进程读取 I/O 计数，默认按写入速度降序。
仅在监控页显示 CPU 卡片时读取温度、`/proc/cpuinfo` 里的各核心频率和 RAPL 封装能耗，频率取各核心均值，功率取相邻采样的能耗差除以时间差。
等待采样或读数不可用时保留单位并显示短横线。
监控页按需启动 `monitor.py`，负责磁盘空间、显存、温度、功耗、主板风扇、进程和详情数据。切换到设置页或收起面板会停止辅助进程。
磁盘速率汇总物理整盘，可用空间取根文件系统。磁盘总览图按实际采样时间显示最近 60 秒。
进程 CPU 以单核为 100%，内存取 RSS。
结束进程须确认，按启动时间、属主和 pidfd 核对目标，只发送 SIGTERM。底部入口打开 Mission Center。
内存按 `MemTotal - MemAvailable` 计算，流量汇总已连接的物理网卡，避免重复计算隧道流量。

- 在 `nix/common/pkgs/panel-stats/` 运行 `node --test shared/stats.test.mjs linux/tests/linux.test.mjs` 和
  `python3 -B linux/tests/test_panel_monitor.py`。仓库根目录运行 `nix build .#panel-stats --no-link`。
- 切换系统并重新登录后，若自定义过启用列表，可用 `gnome-extensions enable panel-stats@lu5je0` 启用。

## Show Desktop Corner

`show-desktop-corner@lu5je0/` 是支持 GNOME 51 的右下角显示桌面扩展，由
`nix/nixos/pkgs/show-desktop-corner/` 打包，`nix/nixos/modules/gnome/default.nix` 安装并默认启用。

- 主屏右下角 `8×8` 逻辑像素区域仅响应左键点击，始终完全透明，悬停、按下和隐藏窗口后均不显示高亮；
  不设置鼠标屏障，不轮询鼠标。
- 每次点击检查当前工作区所有显示器上的普通窗口：有可见窗口时隐藏，桌面没有可见窗口时才还原。
  按工作区累积扩展最小化的窗口及其层叠顺序，焦点使用最近一次隐藏前的窗口。
  例如隐藏 A 后新开 B，下一次点击隐藏 B，再点击还原 A 和 B；原本已最小化的窗口不参与还原。
- 手动还原的窗口立即移出记录；关闭、移往其他工作区的窗口不再还原。
- 任意显示器有可见全屏窗口时，入口同时设为不可见和不接收输入，点击时再次检查。
  未声明 fullscreen、没有装饰且覆盖整块显示器的非最大化窗口也按全屏保护；
  普通最大化窗口不触发该兜底规则。Overview、锁屏和 Shell 模态操作期间禁止切换。
- 不改变全屏合成策略，不修改窗口几何或最大化状态。停用扩展时仅取消本次最小化，不抬高窗口或抢焦点。
- 测试：`node --experimental-vm-modules gnome/tests/show-desktop-corner.test.mjs`；
  Nix 构建也执行这些测试（仓库根目录运行）：`nix build path:.#show-desktop-corner --no-link`。
- 修改后需要重新构建系统并注销重登；Wayland 不支持热重载 Shell。
  用户自定义过 enabled-extensions 时，重登后需执行 `gnome-extensions enable show-desktop-corner@lu5je0`。
  停用：`gnome-extensions disable show-desktop-corner@lu5je0`。

## TileWindow

GNOME Shell 下的窗口管理扩展，是 `kwin/tilewindow` 的移植，逻辑保持一致。
窗口尺寸统一放在仓库根的 `wm/layout.jsonc`（hammerspoon/kwin/gnome 共用），每次按键实时读取。

目录即扩展本体：`tilewindow@lu5je0/`，通过 symlink 安装到
`~/.local/share/gnome-shell/extensions/tilewindow@lu5je0`（setup 模块 `gnome-tilewindow`）。

## 重载

修改 `extension.js` 后：

- Wayland 下正常部署后注销重登。仅调试 JavaScript 时可用上面的扩展热更新流程。
- 改了 `schemas/*.gschema.xml` 需先 `glib-compile-schemas tilewindow@lu5je0/schemas/`
- 启用：`gnome-extensions enable tilewindow@lu5je0`
- 看日志：`journalctl -f -o cat /usr/bin/gnome-shell`

## 快捷键

与 kwin 版一致：Ctrl+Super + H/L（贴边交换）、I/J（居中大/小）、K（最大化）、T（置顶）、W（窗口信息到 journal），Alt+M（最小化）。
Ctrl+Super+O 保留焦点窗口，最小化当前工作区内同一屏幕上的其他普通窗口。该屏只剩上次保留的窗口时，再按还原由快捷键最小化的窗口。
Ctrl+Super+N/P 将当前窗口移到下一个/上一个工作区并跟随。Ctrl+Super+Left/Right 循环切换左右工作区。
切换由 workspace_manager 激活目标工作区，并复刻 `_showWorkspaceSwitcher` 的 WorkspaceSwitcherPopup 指示器；新版 gnome-shell 已移除 `Main.wm.actionMoveWorkspace*`。
动态工作区只有一个实际桌面时可进入末尾空白桌面以创建第二个；已有两个或更多实际桌面时，末尾空白占位桌面不参与快捷键循环。
快捷键定义在 gschema 里，可用 dconf 改（`/org/gnome/shell/extensions/tilewindow/`）。

## 布局配置（wm/layout.jsonc）

hammerspoon/kwin/gnome 共用的统一配置（JSONC，支持 `//` 与 `/* */` 注释），每次按键实时读取，改完立即生效，无需注销。
`rules` 先按 os 分类，`rules[<os>]` 是该系统专属规则、`rules.common` 是所有系统共用的兜底：

```json
{
    "rules": {
        "linux": [
            { "wm": "gnome", "app": "kitty", "size": { "center_j": { "w": 1113, "h": 950 } } }
        ],
        "common": [
            { "size": { "center_i": { "w": { "ratio": 0.6875 } } } }
        ]
    },
    "side": { "width": 1139, "height": 1218 },
    "insets": {}
}
```

- 匹配：先 `rules[<os>]` 再 `rules.common`，各组内从前往后，取第一条「字段全匹配且 size 提供该 mode」的规则；
  每条规则由 `wm` / `app` / `screen` / `host` 四个可选字段 + `size` 组成，字段缺省即通配
- 本端 `os` 固定为 `linux`、`wm` 固定为 `gnome`、`screen` 固定为 `default`；
  `wm` / `app` 可为字符串或数组（数组 = 多端/多 app 共享一条规则）
- 兼容旧的扁平数组写法（`"rules": [ ... ]` 仍可解析，全量当成本系统规则）
- `host` 按本机短主机名匹配（`GLib.get_host_name()`，即 `hostname -s`，可为字符串或数组），
  用于同一份配置在不同机器上用不同尺寸
- 尺寸：`w/h` 为数字（绝对像素）或 `{ratio, offset}`（`max*ratio+offset`）；
  可选 `x/y` 为 `{align, offset}`（align: left/center/right/top/bottom，缺省 center），
  不写 `x/y` 时自动居中
- `side` 给左右贴边用，放置与 kwin 一致（窗口居中在各自半屏内）；`width`/`height` 是上限，
  实际会夹到 workArea（宽 ≤ 半屏、高 ≤ workArea 高），否则固定像素值会压到顶栏和 dock 上
- `insets`（可选，`top`/`bottom`/`left`/`right`）在自动 dock 检测之后再手动扣一圈，
  一般不需要，仅用于自动检测失效或想额外留白的场景
- 内置 fallback 与 `kwin/tilewindow/contents/code/main.js` 的 `layoutConfig` 保持同步

## dock 排除

`getWorkArea()` 在 mutter workArea 基础上动态排除 dock，居中与左右贴边都生效：

- 从 `Main.layoutManager.uiGroup` 里找 name 为 `dashtodockContainer` 的 actor
- 用它的 `staticBox`（dash-to-dock 记录的「显示时」矩形，滑出隐藏时依然有效）与 workArea 求交
- 只裁 dock 贴的那一条边，边的方向由重叠区的细轴推断，所以 dock 换到任意一侧都自动跟随
- 固定 dock（`dock-fixed=true`）自带 struts，workArea 已排除它，交集为 0 不会重复裁；
  其他显示器上的 dock 同理不相交

## 注意

- 全屏窗口（游戏等）完全不碰：`getTargetWindow()` 在焦点窗口 `is_fullscreen()` 时直接返回 null，
  `listCandidates()` 也把它们排除，所以不会被当成 swap 对象推到另一边
- 匹配 key 用 `get_wm_class()` 小写（kwin 侧是 `resourceClass`）
- mutter-18 的 `maximize()/unmaximize()` 无参数（旧版 MaximizeFlags 已移除）
- Ctrl+Super+W 会把当前窗口几何、workArea 与检测到的 dock 矩形打到 journal，用于排查
- `bind()` 在每个快捷键处理函数跑完后调 `scheduleModifierResync()`，绕过 mutter 上游 bug
  （mutter#3636、#3672）：mutter 处理带修饰键的快捷键后，客户端可能收不到 release，
  导致点击被当作 Ctrl+点击。通过虚拟键盘补发 RELEASED 恢复状态。
  必须轮询等到修饰键真正松开才补发，否则会打断按住 Ctrl+Super 连按方向键的连续切换；
  长按超过 3s 就放弃本次重同步。刻意不含 Super——卡住的 Super 在 GTK 侧无默认点击行为，
  而合成它的 release 会让 `overlay-key` 误弹 Overview

## Mark Shot

Mark Shot 由 NixOS desktop 配置安装，包定义在 `nix/nixos/pkgs/mark-shot/`。首次初始化用户配置时关闭登录自启动、托盘和内置全局快捷键。GNOME 通过 `Super+Shift+S` 按需调用系统版 Mark Shot，Wayland 截图使用桌面门户和 PipeWire。
贴图由 GNOME 扩展 `mark-shot-pin@jswysnemc` 置顶，扩展随包安装并加入默认启用列表。
该扩展跳过截图覆盖窗口的 GNOME 窗口动画，并将其从任务栏窗口列表中隐藏，避免 Dash to Dock 临时插入图标。
Dash to Dock 从全屏恢复显示时仅在主题变动后重建图标，避免图标容器宽度短暂变化。
