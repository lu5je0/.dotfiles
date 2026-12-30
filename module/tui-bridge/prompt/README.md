# TUI Bridge 的 Git 与 Zsh 高亮

Linux 和 macOS 版将 Git、Zsh 高亮、输入法和剪贴板编入同一个 `tui-bridge`。每个用户共用一份仓库缓存和线程池。Zsh 和 Neovim 直接连接套接字。

## 构建与验证

在 dotfiles 根目录执行以下命令。

~~~sh
nix build .#tui-bridge
python3 module/tui-bridge/tests/test-server.py "$PWD/result/bin/tui-bridge"
zsh -df module/tui-bridge/tests/test-zsh-cache.zsh
systemctl --user status tui-bridge.socket tui-bridge.service
tui-bridge stats
tui-bridge stats --json
~~~

NixOS 通过 `nix/nixos/profiles/base.nix` 引入 `nix/nixos/modules/tui-bridge.nix`，使用包内的 systemd 用户单元。用户套接字在登录后监听，首个连接启动服务。服务只接收当前用户的本地连接。Linux 共享版通过 `--serve` 使用 systemd 交给它的监听描述符 3。普通命令行的 `-i`、`-j` 和 `--version` 保持兼容。

macOS 使用 `~/.local/state/tui-bridge/socket`。nix-darwin 注册用户级 launchd 代理，首次使用时由 `tui-bridge --ensure` 请求启动。Linux 和 macOS 独立版通过同一命令启动脱离终端的后台进程，无需安装服务。独立 Linux 没有有效的 `XDG_RUNTIME_DIR` 时采用与 macOS 相同的路径。已连接的客户端无需启动器。

关闭最后一个终端后，主进程保持运行。可在重新打开窗口后执行 `tui-bridge stats` 确认 PID 不变。进程退出后，下一次连接会重新请求启动。每个本地 Neovim 独立连接，macOS 输入源恢复目标与订阅按连接保存。

## 通信

`linux/server.cc` 接收连接。每条连接只使用一种协议。首字节为左花括号时，使用 Neovim 的逐行 JSON 协议。首字节为 `S` 时使用独立的统计连接。其余连接使用 Zsh 协议，字段以 ASCII 31 分隔，每帧以 ASCII 30 结束。

| 请求 | 作用 |
| --- | --- |
| C、cwd、PATH | 设置当前连接的工作目录和命令搜索路径，无响应 |
| N、名称列表 | 替换当前连接的可用名称，含函数、内建命令、保留字和可选的别名分类与选项，无响应 |
| G序号、目录 | 返回同一序号和原 GitStatus 的状态字段 |
| H序号、编辑缓冲区 | 返回同一序号及 ZLE 高亮区域，位置按 UTF-8 字符计数 |

每个客户端可独立使用相同序号。Git 和高亮可乱序返回。Zsh 默认在执行命令前关闭连接，下一个提示符重连。快速输入时最多保留一条在途高亮请求，收到旧回复时只重查最新内容。超过 1024 个字符或含记录分隔符的输入跳过高亮。

### Zsh 高亮

每个窗口先发出 G 请求，Git 扫描和高亮元数据同步可以同时进行。Zsh 直接拼接函数名和内建命令名来比较快照。别名定义、函数名、内建命令、保留字、PATH、相关命令的可用性或交互选项变化时重建 N 帧。只切换目录时复用名称列表，更新 C 帧并重新分块。

Zinit 每批延迟加载结束时，Zsh 通过 `atload` 钩子重新同步 C 和 N。若正在编辑命令行，ZLE 会重新请求当前输入的高亮，丢弃加载前尚未返回的结果。普通按键只发送 H。

Zsh 缓存最近一次按 4096 字节分块的 C 和 N，重连时在首次高亮请求之前完整重发。服务端按完整的 N 帧内容复用最近四份解析结果，超过 64 KiB 的帧只用于当前连接。最后一个 Zsh 断开两秒后清理服务端缓存。

重建时 Zsh 在本地对别名进行词法分割，跟踪最多 8 层别名。N 帧中的普通字段是命令名。以 ASCII 29（GS）开头的字段传递分类，`GS 类型 GS 别名` 表示普通别名（`plain`）、缺失命令（`missing`）、后接命令（`next`）或预命令名称（如 `sudo`、`noglob`）。`GS no-comments`、`GS no-autocd` 分别关闭交互注释和自动切换目录的着色。旧客户端仍可只发送名称。别名正文、参数和函数体不会作为元数据发送。

高亮器在一个线程上解析引号、管道、重定向、条件和循环。命令替换、反引号与进程替换共用输入游标，最多嵌套 24 层。未闭合的输入也能着色。路径检查仅使用文件元数据，行尾路径前缀最多检查 256 个目录项。不执行输入、不求值变量或别名正文。依赖运行时展开、复杂别名或自定义语法的命令可能与 Zsh 插件显示不同。

### Git 查询合并

同一目录的并发查询共享一次处理。其他目录在 Git 工作线程里通过 libgit2 确认工作树，只有请求入队早于该工作树上一轮扫描完成时才共享结果。嵌套仓库和独立 worktree 各自处理。新提示符发起的后续查询会重新检查工作树，不等待固定过期时间。

各仓库查询保持串行。单次扫描按目录和文件数量分片，并行检查已跟踪文件。远端直接引用与 HEAD 指向同一提交时，领先和落后计数都是零。上游与推送目标的直接引用指向同一提交时，同次查询只计算一遍。符号引用仍按原路径解析。

每个等待者保留自己的连接 ID 和请求序号。断开连接会移除该连接的订阅，同一目录仍有等待者时继续处理，最后一个等待者离开才取消任务。

### 性能统计

在已配置这些 dotfiles 的 Git 工作树中运行 `python3 module/tui-bridge/tests/bench-zsh.py`。基准用临时套接字启动独立服务，测量回车到提示符就绪、Git 状态返回、按键回显和高亮的时间，并检查每次重连都发送 Git 查询和高亮元数据。测试命令只输入，不执行。

`tui-bridge stats` 输出人类可读表格，`tui-bridge stats --json` 输出单行 JSON。独立连接发送 `S`、US、可选的 `text`、RS。响应以换行和 RS 结束，命令行去掉 RS。统计查询本身不计入连接数，也不会延长 Git 线程寿命。按需读取内存，不记录路径、命令行或剪贴板内容。计数随服务重启清零。

- `clients` 是有协议流量的活跃 Zsh 和 JSON 连接数。执行外部命令时当前 Zsh 会先断开连接，单个标签页运行统计命令时可能看到零个 Zsh。
- `metadata` 是服务端 N 帧解析缓存，`repositories` 是 Git 已打开仓库对象缓存。`hits` 表示命中次数。当前 Zsh 的本地缓存计数可用 `print -r -- $_tui_meta_hits $_tui_meta_misses` 查看。
- `git.requests` 是收到的请求数，`scans` 是实际发起的仓库状态扫描数，`merged` 是共享结果省下的重复请求数，`cancelled` 是断开时移除的订阅数。非仓库路径不触发扫描，已开始的扫描也可能被取消。
- `git`、`highlight`、`desktop` 的 `mean_us` 和 `max_us` 统计排队和处理耗时，单位为微秒，不包括套接字发送及终端绘制。`rss_kib` 为 Linux 报告的常驻内存。

## 资源和源码

共享服务按需启动工作线程。Git 根据当前线程允许使用的 CPU 数设置 2–4 个共享扫描线程，读取失败时使用 2 个。最多缓存四个仓库，每十秒检查一次，释放超过三十秒未用的仓库。

Zsh 连接断开时，服务跳过该连接排队中的请求，正在执行的 Git 扫描在下一个安全检查点停止。已进入的系统调用需要先返回。其他窗口的查询不受影响。

最后一个 Zsh 断开后，服务等待两秒，方便短命令执行完毕后重连。期间没有新 Zsh 接入，就在任务收尾后释放 Git 缓存、线程池和高亮线程。Neovim 连接独立保留。下次查询会自动重建所需线程。

Git 后端来自 [romkatv/gitstatus v1.5.5](https://github.com/romkatv/gitstatus/tree/v1.5.5)，按 GPL-3.0-or-later 使用。仓库包含直接修改的守护进程源码、原始许可证和版本信息。Git 入口为 `src/gitstatus.cc`，高亮入口为 `src/highlight.cc`。专用的 romkatv/libgit2 按 `build.info` 锁定，升级时同步核对 Nix 中的源码哈希与 Git 回复字段顺序。
