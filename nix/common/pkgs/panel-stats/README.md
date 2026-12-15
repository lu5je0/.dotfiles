# Panel Stats

GNOME 顶栏与 macOS 菜单栏使用同一套双环和图表。外环为 CPU，内环为内存。
点击右上角设置按钮进入设置，改动即时保存。左上角返回监控页，图钉可固定面板并允许拖动。
点击任意卡片进入详情，左上角返回总览。趋势图可切换 1 分钟、5 分钟或 1 小时。
详情主图左侧显示五档刻度。CPU、内存、GPU 固定为 0–100%。风扇转速上限按 400 RPM 的倍数向上取整。
网络和磁盘以零为中线，上方为上传或写入，下方为下载或读取。两个方向根据所选时间内各自的峰值独立取整。
动态量程随峰值升高立即扩大，回落时保留原量程 5 秒，切换时间范围时立即重算。
CPU 和内存使用率复用双环读数，每秒采样一次。收起面板或进入设置后，网络总速率、GPU 使用率和磁盘总读写速率每 5 秒采样一次。
以上五项为已启用的卡片保留最近一小时的趋势。网络和磁盘按两次实际采样的时间差计算速率。
展开或固定监控面板时，各项每秒刷新。温度、功耗、风扇、磁盘可用空间和进程列表仅在监控面板展开时采集。
分进程磁盘读写和网络流量只在各自的详情页或标签页采集，离开即停。

CPU 和内存详情分别按 CPU 占用、常驻内存降序显示前 8 个进程，沿用总览的进程行和结束确认。详情没有搜索框或排序切换，保留总览原有的搜索词和排序。设置中的进程开关只控制总览。
CPU 详情在标题旁显示处理器型号，趋势图下方显示核心电压。内存详情显示内存类型和系统报告的频率或传输速率。对于只报告 MT/s 的 DDR 内存，时钟频率由传输速率除以 2 得到。型号、电压和内存规格缺少读数时省略对应字段。
GNOME 按需读取 hwmon 和 udev 的内存设备信息。macOS 按需读取 AppleSMC 的 `VC0C`，首次进入内存详情时通过 `system_profiler` 查询并缓存规格。

磁盘详情默认按写入速度降序排列。网络详情默认打开「连接信息」。切换到「进程流量」后合并统计 TCP 和 UDP，默认按下载速度降序排列。
两张表按可用高度显示排名靠前的进程，点击列头切换排序。按名称或 PID 搜索时先匹配全部进程，再取前几名。缺少权限或差分基线时显示短横线。
全局网速按活动物理网卡统计，进程使用独立数据源，统计窗口和归属范围可能不同。
「连接信息」列出 Wi-Fi 和以太网的协商速率，网卡累计值来自系统接口计数器。
Wi-Fi 显示发送侧链路速率。macOS 可能因隐私设置隐藏网络名称。

- GNOME 仅在「进程流量」页启动已有的 `/run/wrappers/bin/nethogs -t -C`，权限由 Mission Center 模块配置。
  无法启动时仍可查看网卡总速率和连接信息。磁盘按进程读取 `/proc/<pid>/io`。
- macOS 在进程流量页采样 `nettop`，在磁盘页读取 `proc_pid_rusage`。
  内存详情按系统提供的正常、警告和严重三个压力等级绘制独立曲线。

进程区可按名称或 PID 搜索，右侧短条表示相对于当前列表最高值的占用比例。鼠标移入可结束的进程行时，左侧图标会变为结束按钮，点击后需再次确认。
在「通用」的「状态栏主题」中选择「深底」（默认）或「浅底」，调整双环底色和低负载配色。高负载警示色和弹窗外观保持不变。
两端使用 `$XDG_CONFIG_HOME/panel-stats.json`，默认路径为 `~/.config/panel-stats.json`。

- `shared/icons/` 提供两端共用的面板图标。进程列表优先显示应用图标，无法识别的进程使用 `terminal.svg`。
- `shared/` 中的 TypeScript 负责采样计算、图表过渡、进程排序和显示设置。
- `linux/` 包含 GNOME 扩展 `panel-stats@lu5je0`、系统传感器和进程管理。CPU 频率取 `/proc/cpuinfo` 中各逻辑核心报告的 MHz 均值。
- `darwin/` 包含 AppKit 应用，通过 JavaScriptCore 运行共用逻辑。弹窗展开时在应用进程内读取
  AppleSMC 温度和风扇转速，以及 IOReport 的 CPU、GPU 能量计数。温度取各组有效读数的平均值，
  风扇显示最高转速。CPU 频率按各核心在每个频率档位的活跃时间加权，从第二次采样开始与功耗一起显示。
  接口因机型和系统版本而异，缺失时显示短横线。菜单栏双环由 Core Animation 在 250 ms 内平滑过渡到最新弧长和颜色。
  “结束”仅向当前用户的桌面应用请求正常退出，其他进程请在活动监视器中管理。

nix-darwin 将应用安装到 `/Applications/Nix Apps/Panel Stats.app`。默认登录时启动，可在设置页关闭。
通过用户 profile 单独安装时，首次从“应用程序”打开后由应用管理
`~/Library/LaunchAgents/com.lu5je0.panel-stats.plist`。用 `nix run .#panel-stats` 试用不会为临时 store 路径创建登录项。

在仓库根目录运行 `nix build .#panel-stats --no-link` 构建本机版本。Nix 先用 TypeScript 做严格类型检查，
再用 esbuild 为 GNOME Shell 的 GJS 生成 ES 模块，为 JavaScriptCore 生成独立脚本。两端运行时均不依赖 Node.js。

在包目录单独检查两端类型和运行测试时，使用 Node.js 24 及以上版本。

```sh
npm ci --prefix linux --ignore-scripts
tsc -p linux
tsc -p darwin
node --test shared/stats.test.mjs linux/tests/linux.test.mjs darwin/model.test.mjs
python3 -B linux/tests/test_panel_monitor.py
```
