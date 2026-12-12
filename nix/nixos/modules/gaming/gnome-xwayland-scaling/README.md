# GNOME 游戏缩放

`nixos/modules/gaming/default.nix` 通过导入本目录的 NixOS 模块启用：

```nix
imports = [ ./gnome-xwayland-scaling ];
```

`default.nix` 统一定义 Mutter 与 `gnome-settings-daemon` 的覆盖以及 dconf 默认值。
覆盖在主机覆盖之后应用，两个包均追加到原有补丁列表，保留主机专用修复及补丁顺序。
补丁和隔离测试也放在本目录，没有额外的启用选项。

## XWayland 原生分辨率

`xwayland-native-resolution.patch` 添加
`org.gnome.mutter.wayland xwayland-native-resolution` 布尔设置，上游默认行为为 `false`，
游戏模块的 dconf 默认值为 `true`。在 logical 布局、`xwayland-scaling-factor=0`
（自动）时，使用所有 logical monitor 中最大的实际缩放比例，不向上取整，采用
[KWin 的全局比例策略](https://github.com/KDE/kwin/blob/master/src/workspace.cpp#L631)。
physical 布局及手动缩放因子保留上游规则。此设置影响整个 XWayland 实例中的 X11 应用。

补丁让 X11 坐标、窗口尺寸、纹理、damage 和输入区域使用同一个小数缩放因子。
XSettings 的 UI 缩放和原生 Wayland 客户端的 buffer scale 仍为整数。
例如单屏 3840×2160、166.7% 缩放时，XWayland 的当前尺寸为 3840×2160。

小数缩放下，X11 客户端通过 `_NET_WM_MOVERESIZE` 请求移动窗口时，若鼠标仍在同一
窗口上保持单键按下，Mutter 使用按下时记录的桌面坐标作为拖动起点，避免 X11 整数
坐标换算产生误差，导致原地点击 Steam 标题栏时窗口偏移。

多屏共用一个比例和一套 DPI。缩放比例最大的屏幕匹配原生分辨率，低缩放屏幕上的
X11 窗口会经过缩小显示，可能变糊；游戏跟随该屏的 X11 桌面尺寸渲染时会增加像素量。
例如两块物理 4K 屏分别设置为 166.7% 与 100%，共用比例为 1.6667，X11 看到的
屏幕尺寸分别为 3840×2160 与约 6400×3600。两块屏都设置为 166.7% 时均匹配 4K。
显示器增减或缩放变化时，比例随当前最大值更新，不提供每屏独立的 X11 DPI。
X11 输出的位置与尺寸按同一矩形的四条边取整，保证相邻输出共享边界；
显示器仅移动位置时也重新发布尺寸，以处理小数比例下的像素余数。
窗口截图将逻辑裁剪范围向外取整后限制在真实纹理内，保留边缘像素并避免越界读取。

`xwayland-content-scale.patch` 通过 `org.gnome.Mutter.X11.ContentScalingFactor`
发布实际内容比例。配套的设置守护进程补丁使用它同时计算 XResources 和 XSettings，
保留 GNOME 的文字缩放比例。GTK 窗口比例采用实际内容比例的整数部分（最小为 1），
`Gdk/UnscaledDPI` 表达剩余的小数比例，采用
[KDE 的窗口比例和 DPI 分解方式](https://github.com/KDE/kde-gtk-config/blob/master/kded/gtkconfig.cpp#L300)。
例如文字缩放为 1 时，166.7% 对应 `Gdk/WindowScalingFactor=1`、
`Gdk/UnscaledDPI=160*1024`；`Xft/DPI` 和 XResources `Xft.dpi` 同样对应 160 DPI。
与 KDE 移除 `Xft/DPI`、另写 GTK 配置文件的做法不同，这里继续通过 GSD 发布一致的
绝对 DPI，以兼容 GTK2 和直接读取 XSettings 的应用。光标大小按实际内容比例取整，
默认 24 在 166.7% 下对应 40 像素，不随文字缩放变化。Mutter 默认光标、XWayland
光标纹理和 GSD 使用相同的内容比例；比例变化时刷新默认光标，即使整数 UI 比例不变。
physical 布局沿用原有 UI 比例，原生 Wayland 光标仍按客户端的 buffer scale 绘制。
传统 GTK 的控件仍受整数窗口比例限制，这不会让所有 X11 工具包的界面大小自动一致。
SDL 探针不能作为 Steam 主界面缩放正确的验证；Steam 需要恢复其 UI 缩放到 100%，
完全退出后重开，再检查 Chromium 界面的显示比例和实际清晰度。
缺少新 D-Bus 属性时，设置守护进程回退到整数 UI 比例。

更改后重新登录。临时关闭：

```sh
gsettings set org.gnome.mutter.wayland xwayland-native-resolution false
```

恢复模块默认值：

```sh
gsettings reset org.gnome.mutter.wayland xwayland-native-resolution
```

桌面内关闭开关不能卸载补丁。完全回退时，移除 `gaming/default.nix` 中本模块的 import，
再重建系统并重新登录。

## 验证

单独构建 Mutter：

```sh
nix build --no-link --print-out-paths path:.#nixosConfigurations.huskar.pkgs.mutter
```

`smoke-test.py` 接受上面输出的包路径；PATH 需要包含 Python 3、`dbus-run-session`、
`gsettings`、`xrandr`、`glxgears`（mesa-demos）和 `xwininfo`：

```sh
python nix/nixos/modules/gaming/gnome-xwayland-scaling/smoke-test.py /nix/store/…-mutter-51.1
```

脚本在独立 D-Bus、运行时目录和 GSettings 配置中启动 headless Mutter，需要可用的
EGL render node，不替换当前桌面。它检查开关前后的 XWayland 尺寸、100% 至 250%
缩放下的实际 GLX 全屏窗口，以及同缩放/混合缩放双 4K 屏、左右/上下布局、
副屏比例高于主屏、两屏分别全屏、双屏手动覆盖/开关和单屏恢复。
三块 4K 屏使用 150% / 150% / 166.7% 时检查相邻边界；第一屏改为 125% 后，
检查第二屏在 logical 宽度不变的情况下随位置更新 X11 宽度。
两屏分别全屏的检查需要提供 `--x11-library`：测试先创建普通 GLX 窗口，移动到目标屏，
再发送标准 X11 全屏请求，避免测试程序自行选择其他屏幕。
安装 Python 模块 `dbus-python` 和 `python-xlib` 后，加上 `--window-move` 可在
166.7% 缩放下测试 X11 客户端发起的窗口移动。脚本仅向本次启动的 headless Mutter
发送模拟输入，检查三次原地点击后窗口位置不变，并验证实际拖动的距离。
加入 `--settings-daemon`、`--x11-library`、`--sdl-library` 并在 PATH 中提供 `xrdb`，
可同时检查实际 DPI、文字缩放、SDL 的内容比例，以及 GTK XSettings 和光标大小。
三个参数依次接受对应包目录、libX11.so.6 和 libSDL3.so.0 路径，动态库需为宿主架构：

```sh
python nix/nixos/modules/gaming/gnome-xwayland-scaling/smoke-test.py /nix/store/…-mutter-51.1 \
  --settings-daemon /nix/store/…-gnome-settings-daemon-51.1 \
  --x11-library /nix/store/…-libx11-…/lib/libX11.so.6 \
  --sdl-library /nix/store/…-sdl3-…-lib/lib/libSDL3.so.0
```

追加 `--gtk-library /nix/store/…-gtk+3-…/lib/libgtk-3.so.0` 可实际初始化 GTK3 的
X11 后端，读取监视器整数比例与字体 DPI，检查 Chromium GTK3 路径所需的组合比例。
该检查不运行 Steam 或 Chromium 本身。

验证包含本目录坐标补丁、但无 `ContentScalingFactor` 属性的 Mutter 时，添加
`--legacy-content-scale`，检查设置守护进程是否回退到整数 DPI。

脚本不检查实际光标绘制、窗口截图、游戏图像清晰度、鼠标锁定、拖放或热插拔时已有窗口的连续性；
这些需要在重新登录后的桌面中验证。

构建完整系统并准备切换：

```sh
nix build --no-link path:.#nixosConfigurations.huskar.config.system.build.toplevel
sudo nixos-rebuild switch --flake path:.#huskar
```

补丁新增文件尚未被 Git 跟踪时使用 `path:.`，使 Nix 能读取该文件。
