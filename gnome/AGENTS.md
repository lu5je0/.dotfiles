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

[Panel Stats](https://github.com/lu5je0/panel-stats) 独立维护。NixOS 仅在 desktop profile 安装并默认启用预编译包。
GNOME 扩展负责顶栏双环、应用图标映射、窗口定位和淡入淡出。热更新使用构建产物中的扩展目录。
Rust 采样服务维护历史数据，按需启动与 macOS 共用的 GPUI 弹窗。悬停不启动，关闭后等待 150 ms 淡出再退出弹窗进程。
打开面板时左右各留 8 个逻辑像素。固定后可拖动顶部横条。切换图钉时原地保留，重新打开时再回到图标下方。
监控面板展开时每秒采样，收起或进入设置时每 2 秒更新 CPU 和内存双环，并按卡片开关采集 CPU 封装温度、GPU 使用率和温度、总网速和磁盘总读写。最近一小时的趋势只保存在内存中。
进程流量页按需使用 Mission Center 配置的 NetHogs。结束进程须确认，按启动时间和属主核对目标，使用 pidfd 发送 SIGTERM。
设置位于 `$XDG_CONFIG_HOME/panel-stats.json`。构建与测试命令见 [独立仓库的 README](https://github.com/lu5je0/panel-stats#本地开发和验证)。

## Tray Shelf

`tray-shelf@lu5je0/` 是 GNOME 51 的独立托盘扩展，自己提供 `org.kde.StatusNotifierWatcher`。
仅管理 StatusNotifierItem，不接管其他 Shell 扩展的按钮或旧式 XEmbed 图标。不要与 AppIndicator 同时启用。
本地 Wine 包将 Windows 托盘图标发布为带 `XWine` 标记的 StatusNotifierItem。
Dock 调用 `activateWineApp()` 处理已停止的 `wine-*` 启动项时，Tray Shelf 按 `StartupWMClass` 忽略大小写匹配唯一的 Wine 托盘程序名。
匹配后调用托盘 `Activate`，1.5 秒内合并同程序的重复点击，并聚焦重新出现的同名 X11 普通任务栏窗口。
未匹配、同名多图标或 D-Bus 调用失败时按原启动项启动。中键和 Shift/Ctrl 点击沿用 Dock 的设置。
右键后 800 毫秒内，扩展将同名应用新映射的无边框、不可调整大小、跳过任务栏的 X11 普通窗口定位到图标下方。
NixOS 通过 `nix/nixos/pkgs/tray-shelf/` 打包并默认启用。自定义过扩展列表时，重建系统并重新登录后执行
`gnome-extensions enable tray-shelf@lu5je0`。

- 将顶栏图标向下拖出顶栏或拖到箭头上松开即可收起，从弹层拖回顶栏固定，顶栏和收纳区内均可拖动排序。
  收纳区按实际显示的图标数量自适应宽高，尽量排成方形，最多显示 4 列 4 行。超过 16 个图标时显示竖向滚动条，拖到上下边缘自动滚动。
  收纳区没有可见图标时隐藏箭头。应用主动设置为 Passive 时暂不显示。
  收纳区的 DBusMenu 右键菜单打开时暂时隐藏收纳面板，菜单关闭后恢复。
  直接激活图标或执行普通菜单命令时，将托盘项的 D-Bus 连接名告知已启用的台前调度。开关和单选项不触发窗口唤回。
- 左键点击箭头显示收纳区，右键菜单中的「管理托盘图标」可以按应用 ID 固定、替换或恢复图标，支持主题图标名与本地图片。
  应用顺序和收纳状态保存在本机 GSettings 的 `layout`，同 ID 多实例共享设置。
  `~/.dotfiles/gnome/tray-shelf@lu5je0/config.ini` 的 `[tray-shelf]` 只保存图标替换表 `icons`。
  没有该源码目录时图标替换也使用本机 GSettings。Nix 打包排除个人配置文件。
- `node gnome/tray-shelf@lu5je0/tests/tray-shelf.test.mjs` 验证排序、拖放、菜单定位及图像转换。
  `dbus-run-session -- gjs -m gnome/tray-shelf@lu5je0/tests/tray-watcher.js` 在独立总线上测试注册和生命周期。
  `nix build .#tray-shelf --no-link` 同时运行两组测试。
  `bash gnome/tray-shelf@lu5je0/tests/session.sh` 在独立 GNOME 会话验证收纳区尺寸、滚轮滚动和图标减少后的回缩。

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
- 测试：`node --experimental-vm-modules gnome/show-desktop-corner@lu5je0/tests/show-desktop-corner.test.mjs`；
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

与 kwin 版一致：Ctrl+Super + H/L（贴边交换）、I/J（居中大/小）、K（最大化）、W（窗口信息到 journal），Alt+M（最小化）。
Ctrl+Super+T 切换当前普通窗口的置顶状态，跳过全屏窗口。该快捷键由 TileWindow 独立处理，不依赖台前调度。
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
  `wm` / `app` 可为字符串或数组。仅 `app` 忽略大小写，按完整的 `get_wm_class()` 值匹配
- 兼容旧的扁平数组写法（`"rules": [ ... ]` 仍可解析，全量当成本系统规则）
- `host` 按本机短主机名匹配（`GLib.get_host_name()`，即 `hostname -s`，可为字符串或数组），
  用于同一份配置在不同机器上用不同尺寸
- 尺寸：`w/h` 为数字（绝对像素）或 `{ratio, offset}`（`max*ratio+offset`）；
  可选 `x/y` 为 `{align, offset}`（align: left/center/right/top/bottom，缺省 center），
  不写 `x/y` 时自动居中
- 规则可用 `grid` 指定单格 `width/height` 和固定 `base_width/base_height`。每档填整数 `cols/rows`，
  宽高按「固定尺寸 + 格数 × 单格尺寸」向上取整。`x.offset` 和 `y.offset` 只调位置。
- `side` 给左右贴边用，放置与 kwin 一致（窗口居中在各自半屏内）；`width`/`height` 是上限，
  实际会夹到 workArea（宽 ≤ 半屏、高 ≤ workArea 高），否则固定像素值会压到顶栏和 dock 上
- `insets`（可选，`top`/`bottom`/`left`/`right`）在 Mutter 提供的当前显示器工作区内额外留白。居中和贴边共用该区域。
- 内置 fallback 与 `kwin/tilewindow/contents/code/main.js` 的 `layoutConfig` 保持同步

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

Mark Shot 由 NixOS desktop 配置安装，包定义在 `nix/nixos/pkgs/mark-shot/`。首次初始化用户配置时启用托盘，关闭登录自启动和内置全局快捷键。GNOME 通过 `Super+Shift+S` 按需调用系统版 Mark Shot，Wayland 截图使用桌面门户和 PipeWire。
贴图由 GNOME 扩展 `mark-shot-pin@jswysnemc` 置顶，扩展随包安装并加入默认启用列表。
该扩展跳过截图覆盖窗口的 GNOME 窗口动画，并将其从任务栏窗口列表中隐藏，避免程序坞临时插入图标。

## 窗口圆角和阴影

`window-decorations@lu5je0/` 支持 GNOME Shell 51。未最大化时仅为白名单应用添加圆角和焦点阴影。最大化时所有普通应用窗口默认使用 12px 圆角和柔和的焦点阴影，阴影限制在所在显示器内。真正全屏默认不处理。
渲染时按显示器的实际缩放和窗口原点对齐物理像素。调整渲染代码后，在分数缩放下对比启用和停用时的文字清晰度。
优先读取并监听 `~/.dotfiles/gnome/window-decorations@lu5je0/config.json`，文件不存在时使用扩展内的配置副本。
命令行工具和配置说明见 `nix/nixos/pkgs/window-decorations/`。
运行 `node gnome/window-decorations@lu5je0/tests/rules.test.mjs` 和 `bash gnome/window-decorations@lu5je0/tests/session.sh` 验证规则及真实窗口生命周期。

## Gradient Panel

`gradient-panel@lu5je0/` 使用 GNOME 51 的原生顶栏。NixOS 桌面默认安装并启用。已有自定义启用列表时，停用 `transparent-top-bar@ftpix.com` 后再启用此扩展。

- 顶栏文字和符号图标固定为白色，不加投影。主显示器顶部常驻 76 个逻辑像素高的黑色渐变，按 2 倍显示下实测的 152 行透明度绘制，保持在应用窗口下方。
  切换工作区时，每个滑动的壁纸层都复用同一条渐变，位于桌面图标和应用窗口下方。
- `nix build .#gradient-panel --no-link` 构建并验证渐变曲线。`bash gnome/gradient-panel@lu5je0/tests/session.sh` 在独立 GNOME 会话检查壁纸切换、实际像素、概览、最大化和扩展停启。

## Glass Dock

`glass-dock@lu5je0/` 是 GNOME Shell 51 的独立扩展。NixOS 桌面默认安装并启用 Glass Dock，使用 GNOME 收藏夹。

- Glass Dock 和台前调度按应用 ID `io.github.bugaevc.wl-clipboard` 识别剪贴板辅助窗口。保留 Wayland 获取焦点所需的窗口，不为它显示运行图标或卡片，也不将它最小化。
- 默认在每块屏幕右侧显示。右键应用图标使用 GNOME 原生应用菜单，列出已打开的窗口，并按应用能力提供新建窗口、快捷操作、固定或取消固定、退出等选项。
  仅右键分隔线及其所在的图标间隙显示「拓展坞设置」。下载、废纸篓和应用网格没有右键菜单。
  末尾的九宫格打开 GNOME 应用网格。拖动应用到收藏区可固定或排序，各显示器共用 GNOME 收藏夹。
  从 GNOME 文件或 DING 桌面拖动本地文件时，废纸篓接收区高亮。左键在图标上松开后通过 Nautilus 的 TrashURIs 移入废纸篓，可在文件管理器中撤销。
  「自动避让」默认关闭。开启后取消固定预留区，只在窗口与程序坞重叠的屏幕收起。指针悬停在对应边缘可临时唤出，全屏与概览中停用边缘唤出。
  多屏和避让策略保存在 `~/.config/glass-dock.json`，设置窗口和 Shell 通过文件变更通知同步。
- 启用 Tray Shelf 时，普通左键点击已停止的 Wine 程序会先按 `StartupWMClass` 匹配托盘。
  默认图标槽为 40 个逻辑像素，中心距 42 像素。根据图标透明边距校正图形中心，普通图标可见尺寸约为 32 像素，轮廓稀疏的图标最多补偿至 34 像素。九宫格只补偿一半透明边距，可见尺寸约为 26 像素。补偿不改变按钮范围。
  玻璃先沿 Dock 长轴模糊，再按同一处圆角法线计算两个方向的折射。两端有对称高光，外沿暗线宽半个逻辑像素。整数缩放按纹理像素插值，分数缩放用硬件线性过滤合并相邻采样。
  滑动时按当前显示器边界裁剪 Dock。背景取样区域到达屏幕边缘后保持不动，由着色器处理剩余位移和小数像素，避免把相邻屏幕的内容折射进来。
  每块屏幕的玻璃单独克隆壁纸、桌面层和接近取样区的窗口，预留 24 个逻辑像素覆盖窗口阴影。远处窗口移动或刷新内容时复用玻璃滤镜缓存。台前调度等容器的子元素可能画到容器边界之外，因此保留整个容器的实时投影。
  运行圆点直径在图标槽小于 33 像素时为 3 像素，否则为 4 像素。高分屏圆点中心距玻璃外边缘 6 个逻辑像素，1 倍缩放下保留半像素抗锯齿边缘。数字角标优先取 Unity LauncherEntry 的可见计数，缺失时按 GNOME 通知源汇总，同一应用不重复相加。
  概览和全屏时滑出，退出后滑回。点击打开或还原，中键或 Ctrl、Shift 点击已运行的应用打开新窗口。
  GNOME 的原生最小化和还原动画以窗口所在显示器的完整应用按钮为目标。仅主屏显示 Dock 时统一使用主屏按钮，自动避让和悬停放大期间沿用按钮静止时的位置。
  台前调度开启时，中键启动应用或新开窗口会将新窗口加入所在屏幕的前台组。原有卡片保持收起，Ctrl、Shift 点击仍按普通规则切组。
  固定显示时，最大化窗口与玻璃内缘间隔 1 个逻辑像素，预留区域不参与概览拖放命中。分隔线按显示器缩放对齐到物理像素，玻璃着色器将线内各 RGB 通道减去 57（按 8 位色值计算，最低为 0）。
- 启动动画每次 700 毫秒，峰值为图标尺寸的 32.5%。应用就绪后完成当前弹跳。再次点开已运行的应用仅压暗。
  启动序列存在时只暂时屏蔽 Mutter 的全局等待光标，保留应用设置的光标。停用时释放信号、工作区预留空间并恢复概览原生 Dock。
- 系统包的设置命令示例为 `gsettings --schemadir /run/current-system/sw/share/gnome-shell/extensions/glass-dock@lu5je0/schemas set org.gnome.shell.extensions.glass-dock position bottom`。
  `position` 支持 `right`、`bottom`、`left`，`icon-size` 支持 28 至 80。默认关闭 `magnification`，开启 `launch-animation`、`show-folders` 和 `refraction`。
- `nix build .#glass-dock --no-link` 单独构建。运行 `node gnome/glass-dock@lu5je0/tests/glass-dock.test.mjs` 检查布局和曲线，
  `bash gnome/glass-dock@lu5je0/tests/glass-dock-session.sh` 在临时 HOME 与独立双屏 GNOME Shell 中验证玻璃、运行圆点、通知角标、光标、设置、拖动、窗口避让、托盘与文件管理器。

## 台前调度

`stage-manager@lu5je0/` 支持 GNOME Shell 51。NixOS desktop 安装扩展，快速设置里的「台前调度」默认开启。
自定义过 enabled-extensions 时，重建系统并重新登录后执行 `gnome-extensions enable stage-manager@lu5je0`。

- 每个工作区、显示器独立维护窗口组。点击左侧缩略图切换整组，Shift+点击或拖入只将最前面的窗口加入当前组。点击 Shell 壁纸收起或恢复当前组。
  点击同一应用多窗口卡片的图标可展开预览，单独拖出任一窗口。再次点击图标或壁纸收拢预览。拖动标题栏到左侧松开拆组，已有同应用的独立卡片时归回该卡片。
  常驻卡片上鼠标移动超过 5 个逻辑像素取消点击。继续横移约 77 像素或纵移约 55 像素时开始拖出，斜向和窄屏相应缩短距离。卡片离位时用 240 毫秒阻尼动画过渡，抓取点移到距可见窗口左上角向右 48、向下 24 个逻辑像素处。预览和外部阴影随水平距离非线性放大并转正，向右移动约 0.75 倍卡片最大宽度后达到原尺寸。沿原路拖回可缩小，侧栏右侧保留一段取消区域。触摸和临时侧栏沿用直接拖出，越过侧栏即可松手合组。
  仅当前组有多个窗口时，拖动标题栏进入左侧 1.9 倍卡片最大宽度内才会缩小。窗口先正面等比缩小，最后约五分之一行程逐渐倾斜，拖回时沿原曲线放大。缩放时原抓取点随指针移动，松手后用 520 毫秒阻尼动画对齐卡位，不再额外翻转。单窗口组保留系统左侧贴靠行为。
  触屏轻点卡片时抬手切换，单指拖入桌面合组，拖回侧栏松手取消。
  开启「仅主显示器使用工作区」时，副屏沿用同一组窗口。
  左右切换工作区时，常驻卡片和图标跟随各自的桌面移动。切换动画复用实时卡片层，临时克隆不接收输入，手势取消或切换结束时自动移除。
  仅保留相邻工作区的常驻卡片层，空闲时提前准备已收起的窗口。保留层透明且不参与点击命中，进入概览、锁屏或停用时释放。
  切换时新窗口在前方展开，旧窗口收进选中的卡位，其余卡片和滚动位置保持不变。展开和收起分别使用按 macOS 窗口右缘轨迹拟合的阻尼曲线。左缘内收量、左右边高度差随右缘进度变化，快速切换沿用当前动画帧。常驻卡片按窗口尺寸和宽高比计算投影，窗口改变尺寸时图标跟随下沿。
  从 Dock 激活已有卡片的窗口时，仅播放卡片展开动画。焦点同步前先隐藏真实窗口，避免系统恢复动画改写位置或闪出一帧。多窗口组展开时，最后点击的窗口及其预览位于组内最上层。
  Glass Dock 中键操作后 5 秒内，将匹配应用的首个新窗口加入原前台组，优先于按应用自动分组。切换工作区、前台组变化或再次按下按键时放弃合组。
  托盘操作后 1.5 秒内，收纳区保持打开时，首个普通窗口若属于托盘进程，或可执行文件相同且窗口类名匹配程序名，首帧后立即激活并按焦点切组。其他弹出菜单下尚未获得焦点的新窗口等菜单释放输入后再分组。
  当前工作区的后台卡片若在这段时间内请求注意，仅当该窗口是托盘进程唯一受管理的窗口时唤回一次。操作失败、切换焦点或工作区、打开普通窗口或收到下一次按下事件时取消匹配。
  GNOME 应用和窗口切换器按最近聚焦顺序排列前台窗口与台前调度自动收起的卡片，手动最小化的窗口排在后面。沿用系统的工作区过滤设置。Alt+Tab 的展开与收起用时 347 毫秒，Super+Tab 和 Dock 激活仍为 520 毫秒。
  有自动收起的卡片时，应用切换器优先选择普通窗口，未聚焦的置顶窗口仍可手动选择，排在手动最小化的窗口之前。应用内切换和独立窗口切换沿用原有顺序。
  手动最小化的窗口收进左侧卡片，当前组空了就显示桌面。关闭当前组最后一个窗口时，在同一工作区和显示器内按 Alt+Tab 的聚焦顺序恢复上一组，手动最小化的组排在最后。卡片所在位置不决定恢复顺序。点击壁纸收起窗口不会触发自动展开。
- 按可用高度分配三至六个卡位，滚轮翻看其余组。常驻卡片带透视和渐变阴影，悬停时恢复窗口原亮度。两种布局悬停时都以中心为基准放大 8%。缩放和明暗分别使用实测曲线，快速划过时沿用上一段运动的方向后再回落。
  鼠标或触屏按下时，卡片逐渐缩至常态尺寸的 92%，按住时保持。松开后从当前帧展开，转为拖动时从按压后的尺寸开始，取消则恢复。
  常驻卡片和点击区域位于桌面图标上方、应用窗口下方。窗口左侧剩余空间不超过常驻侧栏宽度的 1/5 时，卡片向左滑出屏幕。
  在 GNOME 概览中切换组时，退出动画开始前收起原组并还原选中组。返回桌面时仅将常驻卡片从左侧滑入，不重复缩放窗口。
  最大化或关闭「显示最近使用的应用」时收起，指针在最左侧 1 个逻辑像素停留 240 毫秒后滑到窗口上方，提前移开则取消。移出侧栏后滑回。
  全屏窗口及覆盖整屏的非最大化无边框窗口会隐藏卡片，并停用该显示器的左边缘触发区和壁纸点击切换。
  全屏时，同屏另一组的窗口持续获得焦点 220 毫秒后才自动切换。焦点短暂离开再返回时保留全屏组，手动最小化和概览选择照常生效。
  临时滑出的卡片使用正面布局，保留窗口原始宽高比和亮度。
  切换「同一应用的窗口一起显示」会重新分组。
- 置顶窗口在切换卡片时保持可见。聚焦该窗口再按 Ctrl+Super+T 取消置顶后，窗口加入当前前台组，同应用的后台卡片保持收起。没有前台组时，窗口单独成组。
  跨工作区固定窗口、对话框和 Desktop Icons 的桌面图层不单独接管。启用前已最小化的普通窗口也显示为卡片，停用时仅还原扩展主动收起的窗口。
  卡片和拖动预览使用合成器窗口克隆，随应用绘制实时更新。应用在最小化时暂停绘制会保留最后一帧。
  从小卡片放大时，带窗口装饰的实时预览在宽高都达到原尺寸的 70% 时刷新一次窗口内容。卡片圆角遮罩完全淡出后直接绘制窗口，拖回时恢复遮罩。
  XWayland 下的 Steam 客户端最小化后会清空画面，卡片保留收起前的合成器纹理，展开后释放。这一例外不适用于游戏。
- `node gnome/stage-manager@lu5je0/tests/stage-manager.test.mjs` 验证分组、透视和动画几何。
  `bash gnome/stage-manager@lu5je0/tests/stage-manager-session.sh` 在临时 HOME 和独立 D-Bus 会话中安装 ZIP，以无头 GNOME Shell、文本编辑器、计算器和 Kitty 验证点击、拖放、全屏、跨工作区切换顺序以及动画中关闭窗口与停用扩展。
  单包构建用 `nix build .#stage-manager --no-link`。
