# tui-bridge API

## 维护约定
- 如果 agent 修改了 `tui-bridge` 的协议、事件格式、平台行为、构建流程，或 Neovim 侧接入位置，必须同步更新本文件。
- 如果任务同时涉及 Neovim 配置，需同时阅读 `vim/AGENTS.md`。

## 总览

### 架构
- `tui-bridge.c`: 解析和校验顶层 JSON 请求，序列化响应及 IME 事件。Linux 和 macOS 共享模式下还负责按连接管理 IME 状态和路由消息。
- `bridge-server.h`: Unix 共享模式（`TUI_BRIDGE_SHARED`）下供 C++ 服务端调用的 C 接口。
- `request-dispatch.c`: 请求分发层，负责 `module` / `method` 路由、参数语义校验，以及把请求映射到 IME/clipboard 能力。
- `third_party/cjson/`: vendored `cJSON` 源码，统一用于请求解析、事件输出与响应 JSON 序列化。
- `win/im.c`: Windows IME 实现层。
- `win/clipboard-bridge.c`: Windows 剪贴板实现层（直接调用 Win32 剪贴板 API `OpenClipboard` / `GetClipboardData` / `SetClipboardData`）。
- `win/platform.c`: Windows 平台初始化（控制台编码等）。
- `mac/im.m`: macOS IME 实现层。
- `mac/clipboard-bridge.m`: macOS 剪贴板实现层（直接调用 AppKit `NSPasteboard`）。
- `mac/platform.c`: macOS 平台初始化。
- `linux/im.c`: Linux IME 实现层。通过 Fcitx5 的 `CurrentInputMethod` 选择当前引擎，再调 Rime 的 `org.fcitx.Fcitx.Rime1` 或 WeTypeX 的 `org.fcitx.Fcitx.WeTypeX1` 读写内部中英文状态。
- `linux/clipboard-bridge.c`: Linux 剪贴板实现层（libwayland-client + data-control 协议；优先 `ext_data_control_v1`，回退 `zwlr_data_control_unstable_v1`，两者结构相同，经内部 vtable 共享处理逻辑）。
- `linux/platform.c`: Linux 平台初始化。
- `linux/protocol/*.xml`: vendored Wayland data-control 协议定义，构建时由 `wayland-scanner` 生成代码到 `linux/gen/`（gitignored）。

### 运行方式
- Unix 共享服务统计用 `tui-bridge stats` 或 `tui-bridge stats --json`，通过私有套接字读取当前服务的累计计数。统计查询不得计入客户端数、触发 Git 初始化或改变空闲回收时间。
- 交互模式: `tui-bridge -i`
- 单次调用: `tui-bridge -j '<json>'`
- 版本号: `tui-bridge --version`，输出 `VERSION` 文件中的 `x.y.z`；不初始化平台功能。

### Unix 共享服务
- 首次连接时按需启动。关闭全部终端或 Neovim 后保留每用户一个进程，不因空闲退出。按连接维护 IME 恢复目标和订阅，系统输入源与剪贴板仍由桌面共享。
- macOS 固定使用 ~/.local/state/tui-bridge/socket。nix-darwin 激活时在当前控制台用户的 GUI 会话中补注册 org.nixos.tui-bridge，已注册时仅在 plist 变化后重新加载。无图形会话时由系统在登录时注册。--ensure 通过 launchctl kickstart 按需启动，不能带 -k。AppKit 和 Carbon 的请求在主线程串行执行。WezTerm 使用系统 nc 按 pane 转发 IME，禁止通过 OSC 转发剪贴板操作。
- 仅 Nix 版本使用用户服务。独立版 --ensure 通过 posix_spawn 创建独立会话，后台执行 --serve-local，关闭终端后继续运行。linux/local.cc 对私有目录和同 UID 套接字做检查，用进程锁排除并发启动。独立 Linux 优先使用 $XDG_RUNTIME_DIR，缺失时使用与 macOS 相同的路径。
- NixOS 用 systemd 用户套接字按需启动共享服务。每个用户使用私有的 $XDG_RUNTIME_DIR/tui-bridge/socket（目录 0700，套接字 0600），服务检查连接者 UID。--serve 使用 systemd 的监听描述符 3，不暴露 TCP 端口。
- linux/server.cc 在同一监听端点按首字节识别连接类型。S 保留给独立的统计连接，统计协议和计时实现在 linux/stats.cc。Neovim 使用单行 JSON，Zsh 通过 zsh/tui-bridge.zsh 使用 US 分字段、RS 分帧的 C、N、G 和 H 请求。详见 prompt/README.md。响应按递增连接 ID 分发，禁止按可复用的描述符路由。输入、剪贴板及命令行原文不得写入日志。
- 本机 Linux 和 macOS 的 Neovim 通过 vim.uv 连接，冷启动或遇到过期的套接字时调用 --ensure 并重连一次，SSH 和 WSL 保留独立通道，退出请求优先写入现有连接。Zsh 默认只在编辑时连接，执行命令前关闭。启动时连不上套接字就只显示基础提示符，跳过 Git 状态与语法高亮。Pico 和 Kitty 直接处理分屏的 `ime_enabled` 用户变量。
- 高亮元数据按连接隔离。N 帧中以 ASCII 29 开头的字段表示别名分类或 Shell 选项，其他字段仍为名称。调用 emulate 前先保存用户的 INTERACTIVE_COMMENTS 与 AUTO_CD。只传别名名称和用途，不传正文。解析命令替换时保留外层命令状态，限制递归深度和路径查询次数，禁止求值或执行输入。
- Zsh 先发送只依赖工作目录的 G，再同步 C/N，首个 H 必须排在 C/N 之后。只缓存最近一次元数据和按 4096 字节分块的 C/N，目录改变时重新打包，重连时始终重发。长 G/H 使用局部数组，不能覆盖缓存。服务端按完整 N 帧复用最多四份解析结果，超过 64 KiB 的帧只用于当前连接。修改后在仓库根目录运行 zsh -df module/tui-bridge/tests/test-zsh-cache.zsh。
- GitRequests 按目录合并仍在处理的请求。跨目录合并必须由 libgit2 确认同一工作树，严禁按路径前缀猜测。只允许复用入队时还没完成的结果。回复按连接分别补回标签，已完成的扫描不能用时间窗口复用给新请求。
- Git 扫描池按 Linux CPU 亲和性或 macOS 硬件并发度使用 2–4 个线程。目录缓存命中后仍须检查已跟踪文件。上游和推送分支指向同一提交时仅在本次查询内复用领先、落后计数。
- Zsh 断开时取消其高亮和 Git 订阅。同目录最后一个等待者退出时才取消扫描，正在扫描的任务在安全检查点退出。最后一个 Zsh 断开两秒后回收 Git 线程池、仓库缓存和高亮线程。保留 Neovim 连接，下一次查询按需重建。
- Linux 和 macOS 均构建共享版，Nix 设置 TUI_BRIDGE_MANAGED=1 并提供依赖，build.sh 调用 prompt/Makefile，额外依赖 C++17、zlib 和 romkatv/libgit2。根仓库运行 nix build .#tui-bridge 会运行高亮和多客户端集成测试。独立 build.sh 首次使用 CMake 编译 prompt/build.info 锁定的 libgit2，下载后校验 SHA-256。独立版执行 python3 tests/test-server.py "$PWD/build/tui-bridge" --unmanaged 测试并发启动。
- 共享服务的源码包含 GPL-3.0-or-later 的 GitStatus，保留 prompt/LICENSE 和上游版权说明。修改协议或缓存策略时同步更新 prompt/README.md、tests/test-server.py 和相应客户端。

### 构建说明
- 统一入口：`./build.sh [output]`
- 默认行为就是按当前环境自动选择：macOS 下构建 mac 版本，WSL / Windows 环境下构建 Windows 版本，非 WSL 的 Linux 下构建 Linux 版本
- 构建会一并编译 vendored 的 `third_party/cjson/cJSON.c`，不依赖系统安装的 `cJSON` 开发包
- Linux 构建依赖：`gcc`、`pkg-config`、`wayland-scanner`、`libwayland-dev`、`libdbus-1-dev`、`libx11-dev`；运行时动态链接 `libwayland-client`、`libdbus-1` 与 `libX11`。
- `VERSION` 是版本号的唯一来源；`build.sh` 将它注入 `TUI_BRIDGE_VERSION` 编译宏。
- 默认输出 `build/tui-bridge`（Windows 为 `build/tui-bridge.exe`），构建产物不写入 Git，也不自动安装；传入输出路径时相对当前模块目录解析。
- Nix 包定义位于 `nix/common/pkgs/tui-bridge/default.nix`，复用 `build.sh` 与 `VERSION`，通过共用软件清单在 NixOS / nix-darwin 原生构建安装。Linux 依赖由 Nix 链接，无需 nix-ld。根 flake 在 x86_64-linux 和 aarch64-darwin 上提供 `nix build .#tui-bridge`。
- WSL 使用 Windows 的临时目录构建再复制输出；编译器通过 `WIN_CC` 覆盖，默认 `gcc.exe`（MSYS2 默认 `gcc`）。Windows 构建静态链接编译器运行库，系统 DLL 仍由 Windows 提供。

### Release 与安装
- `.github/workflows/build-tui-bridge.yml` 在推送 `tui-bridge-v<VERSION>` tag 时构建 macOS arm64、Windows x86_64、Linux x86_64/aarch64 二进制，全部通过版本检查后发布 GitHub Release；tag 必须与 `VERSION` 一致。手动运行分支 workflow 只构建，运行 tag 才发布。
- Release 资产：`tui-bridge-macos-arm64`、`tui-bridge-linux-x86_64`、`tui-bridge-linux-aarch64`、`tui-bridge-windows-x86_64.exe`、`SHA256SUMS`。
- Linux 在对应架构的 Ubuntu 22.04 runner 上原生构建；其他 glibc Linux 需提供上述动态库，NixOS 通过仓库已有的 `programs.nix-ld` 提供加载器与库。
- Neovim 的 `ext/tui-bridge/installer.lua` 按 `VERSION` 下载固定 tag；WSL 选择 Windows 产物，Neovim 仅支持 macOS、Linux 与 WSL，均安装为 `~/.local/bin/tui-bridge`，不使用 `.exe` 安装后缀。
- 原生 Linux / macOS 的 Neovim 优先校验并使用 PATH 中的 helper（包括 Nix 安装）。存在 `/nix/store` 目录时禁止下载：缺失或版本不符仅提示通过 Nix 安装或更新，`:TuiBridgeInstall` 同样只检查；其他环境保留下载到 `~/.local/bin`，不修改包管理器目录。WSL 始终使用 Windows 产物；显式 `install_dir` 保持隔离，但不绕过 Nix 的下载限制。
- Linux 的 `aarch64` / `arm64` 架构均选择 `linux-aarch64` 资产；WSL 仅支持 x86_64，不将 WSL ARM 误识别为原生 Linux ARM。
- 仅启用需要 helper 的后端（含 macOS / 本地 kitty 的退出切换）、实际调用 bridge 或执行 `:TuiBridgeInstall` 时检查版本和安装；模块加载与退出均不触发下载。版本检查、下载、SHA256 校验与候选文件版本检查使用异步子进程。
- 安装在目标目录下使用临时目录与安装锁；校验成功后原子替换。失败保留已有文件，只提示一次，通过 `:TuiBridgeInstall` 重试。五分钟前遗留的安装锁可自动清理，正常退出会终止安装并清理临时文件与锁。
- bridge 就绪后才接管 Neovim 剪贴板，并按当前输入上下文同步 IME，不重放安装期间的操作。
- WezTerm 使用同一个 `VERSION`，Windows 端通过 `wslpath -w` 解析默认 WSL 发行版中 `~/.local/bin/tui-bridge` 的路径，macOS 优先查找 PATH，再使用本机 `~/.local/bin/tui-bridge`；首次使用时校验版本，不负责下载。

## 协议

### Unix 共享进程的 C 接口
- C++ 入口把普通命令行参数交给 `bridge_cli_main(argc, argv)`。服务端调用一次 `bridge_server_init()`，由同一个工作线程串行调用 `bridge_client_request(client_id, json_line)` 和 `bridge_client_disconnect(client_id)`。每条连接使用独立的 64 位 ID，与 JSON 的请求 `id` 无关。
- 传输层实现 `bridge_server_send(client_id, json_line)`。请求线程和 IME 监听线程都能调用它，回调须在返回前复制消息到线程安全的发送队列，不能重入 C 接口。消息不含末尾换行，分帧由传输层负责。共享模式下响应只发给请求方，不写 stdout。
- 每条连接分别记住最近一次成功的 `ime.normal` 结果和 `ime.watch` 订阅。断开时丢弃两者。剪贴板及实际输入法仍由桌面会话共享。

### 请求格式
每行一个 JSON 对象：

```json
{"id":1,"module":"ime","method":"normal","params":{}}
```

字段：
- `id`: 整数，请求 ID。
- `module`: `ime` 或 `clipboard`。
- `method`: 模块方法名。
- `params`: 对象，必须是 JSON object（不能是 `[]`）。

### 响应格式
成功：

```json
{"id":1,"ok":true,"result":{}}
```

失败：

```json
{"id":1,"ok":false,"error":{"code":"INVALID_REQUEST","message":"..."}}
```

### 错误码
- `INVALID_REQUEST`: 请求字段非法。
- `INVALID_MODULE`: 不支持的模块。
- `INVALID_METHOD`: 不支持的方法。
- `INVALID_PARAMS`: 参数不合法。
- `IME_FAILED`: IME 调用失败。
- `INTERNAL_ERROR`: 共享模式下无法为连接分配状态。
- `CLIPBOARD_FAILED`: 剪贴板调用失败。

## IME

### 终端适配

OSC 1337 的 `ime_enabled` 只接受单个 ASCII 数字 `0`（暂停）或 `1`（允许）的标准 Base64。WezTerm 的 Lua 回调接收解码值，按聚焦分屏在本地构造下面的 `ime.normal` / `ime.insert` 请求。不可把来自终端的 JSON 或参数交给 helper。macOS 保留同一分屏的连接，Linux 和 Windows 保存并回填上一次暂停前的状态。重复消息不覆盖保存值。

### IME 接口
1. `ime.normal`
- 请求：`{"id":1,"module":"ime","method":"normal","params":{}}`
- 结果：`{"state":"ascii"}` 或 `{"state":"ime"}`
- 说明：
  - macOS: 记录当前（Esc 时刻）的输入源，然后切换到英文输入源。无论当刻是中文还是英文都会记录，供 `insert` 精确还原。返回 `ascii`。
  - Windows: 将前台窗口 IME 切到英文状态，并保存当前 IME open/close 状态。返回值是**切换前**的状态（`ime`/`ascii`），供无状态调用方记住稍后要还原成什么（无前台 IME 时默认 `ascii`）。
  - Linux: 通过 D-Bus 把当前 Rime 或 WeTypeX 引擎切到英文，并保存状态。返回值是**切换前**的状态（`ime`/`ascii`）。Fcitx5 未运行或当前引擎的接口不可用时返回 `IME_FAILED`。

2. `ime.insert`
- 请求：`{"id":2,"module":"ime","method":"insert","params":{}}`
- 可选参数：`{"id":2,"module":"ime","method":"insert","params":{"restore":"ime"}}`
- 结果：`{"state":"ime"}` 或 `{"state":"ascii"}`
- 说明：
  - macOS: 还原 `normal`（上次 Esc）时记录的输入源。若当刻是英文则保持英文（返回 ascii）；是非英文源才切回并返回 ime。忽略 `restore` 参数。
  - Windows: 若带 `params.restore`（`ime`/`ascii`），直接按它设置并返回；否则回退到进程内 `normal` 保存的 open/close 状态。`restore` 用于 SSH → WezTerm 这条每次都是全新进程、进程内无记忆的链路：由 WezTerm Lua 记住 `normal` 的返回值，再在 `insert` 时回填。
  - Linux: `params.restore` 优先，否则用当前连接（命令行模式下为当前进程）最近一次 `normal` 保存的状态，缺省为 `ascii`。目标是 `ime` 时将当前 Rime 或 WeTypeX 引擎切回中文，目标是 `ascii` 时不改变当前状态。

3. `ime.watch`
- 请求：`{"id":3,"module":"ime","method":"watch","params":{"enable":true}}`
- 结果：空对象 `{}`
- 说明：
  - 需要使用交互模式（`-i`）或 Unix 共享服务的长连接。
  - macOS: 监听输入源变化，并主动推送输入源变更事件。
  - Windows: 监听前台窗口中文输入法内部中/英文状态变化，并主动推送状态变更事件。当前实现基于轮询前台窗口 IME 状态，而不是系统级输入源通知。
  - Linux: 独立线程每 200ms 轮询当前 Rime 或 WeTypeX 引擎的 `IsAsciiMode`，语言改变时只向订阅者推送事件。共享服务收到首个订阅后启动轮询，最后一个订阅取消或断开时停用轮询。

Neovim 的 IME 适配层只调用 `normal` / `insert`，不提供 keeper、`watch` 或事件订阅接口；上述原生监听 API 仍保留。

Neovim 退出时，macOS 和 Linux 优先直接写入共享连接，无法立即写入时与 WSL 一样使用已安装 helper 的 detached `-j` 单次 `ime.normal`，stdio 关闭且不等待响应；macOS 日常模式切换仍用 XkbSwitchLib。macOS / 本地 kitty 在 IME setup 时异步准备 helper，退出时缺失则跳过。OSC 宿主在挂起和退出时发送 `ime_enabled=MQ==` 解除暂停，本地 Kitty 再请求英文。WeTypeX 切到内部英文后仍处于激活状态，shell 可继续用 Shift 切回中文。

### IME 事件
当 `ime.watch` 启用后，输入法变化时会主动推送事件（无 `id` 字段）。事件契约在各平台统一：始终带 `source_id` 与归一化的 `state`（`ascii`/`ime`）：

```json
{"event":"ime_changed","source_id":"com.apple.keylayout.ABC","state":"ascii"}
{"event":"ime_changed","source_id":"com.apple.inputmethod.SCIM.ITABC","state":"ime"}
{"event":"ime_changed","source_id":"ime","state":"ime"}
{"event":"ime_changed","source_id":"ascii","state":"ascii"}
```

说明：
- `state` 是跨平台归一化信号，调用方统一按 `state` 判断，不要按平台分叉。
- macOS: `source_id` 是系统输入源 ID；`state` 由「当前源是否等于 ASCII 源」推导——ASCII 源为 `ascii`，任意非 ASCII 源（中文/日文等 IME）为 `ime`。
- Windows: `state` 表示中文输入法内部的中/英文状态；`source_id` 为兼容旧调用方保留，值与 `state` 相同，不要当作真正的输入法 ID。
- Linux: `state` 表示当前 Rime 或 WeTypeX 的内部中英文状态，`source_id` 与 `state` 相同。

## Clipboard

### Clipboard 接口
1. `clipboard.output`
- 请求：`{"id":3,"module":"clipboard","method":"output","params":{"eol":"lf"}}`
- 可选参数：`{"selection":"primary"}`
- 结果：`{"text":"..."}`；始终只读文本，图片不会改变此响应格式，供 Neovim 的同步 / 异步文本剪贴板继续使用。
- 说明：当前仅支持 `eol=lf`。

2. `clipboard.input`
- 请求：`{"id":4,"module":"clipboard","method":"input","params":{"text":"hello"}}`
- 可选参数：`{"selection":"primary"}`
- 结果：空对象 `{}`。

3. `clipboard.image`（仅 macOS）
- 请求：`{"id":5,"module":"clipboard","method":"image","params":{}}`
- 结果：`{"mime":"image/png","data":"<base64>"}`；无图片时 `data` 为空字符串。
- 优先读取 PNG，否则将 TIFF（包括系统截图）转换为 PNG；PNG 超过 64 MiB 或转换失败返回 `CLIPBOARD_FAILED`。
- 读取系统剪贴板，忽略 selection 参数；其他平台返回 `INVALID_METHOD`。
- `bin/common/p` 在 macOS 优先使用已安装的 tui-bridge，先读图片、无图片再读文本；图片仅在重定向、管道或 `-f` 时输出原始 PNG。Linux / WSL 保留原有图片后端，SSH 使用 OSC52 文本通道。

### 剪贴板验证
- `python3 -m unittest discover -s module/tui-bridge/tests` 验证 `p` 的文本 / PNG 输出、终端保护、旧 helper 与异常 MIME / base64 响应。
- macOS 构建后，在模块目录执行 `clang -fobjc-arc -framework AppKit tests/clipboard-mac.m -o build/test-clipboard`，再运行 `build/test-clipboard /绝对路径/.dotfiles`。
- 原生测试需能访问系统剪贴板，临时写入文本、PNG、TIFF 与混合类型，验证 `p` 导出及原有 `clipboard.output` 的文本响应，结束时恢复原剪贴板各 item 的全部类型。

### selection 参数
- 取值 `regular`（默认，缺省等价）或 `primary`；其他值返回 `INVALID_PARAMS`。
- `regular` = CLIPBOARD（Neovim 的 `+`），`primary` = PRIMARY selection（Neovim 的 `*`，即鼠标划选 / 中键粘贴）。
- 两个 selection 完全独立：一次调用只读或只写其中一个，想两个都写就调两次。这是有意的：写 regular 时兼写 primary 会把用户刚用鼠标划选的内容覆盖掉。
- Windows / macOS 只有一个系统剪贴板，两端都从它读写，`selection` 被接受并忽略。

### Linux 平台说明
- 实现基于 Wayland data-control 协议（优先 `ext_data_control_v1`，回退 `zwlr_data_control_unstable_v1`），首次 clipboard 调用时惰性连接 `$WAYLAND_DISPLAY` 并启动常驻事件线程。
- `clipboard.input` 写入后由 tui-bridge 进程本身持有 selection 并响应其他应用的粘贴请求，因此 **`-j` 单次模式写入的内容会随进程退出而失效**；Wayland 下写入剪贴板需要常驻进程。Neovim 优先用共享服务，服务不可用时回退到 `-i`。读取不受此限制。
- regular 与 primary 各自一套状态（source / text 副本 / offer），互不影响；一个 source 也只能支撑一个 selection。读取时如果当前就是我们自己持有该 selection，直接返回本地副本；否则从最新的 offer `receive`。不能改成读自己的 offer：发 `send` 和读管道是同一个线程，会死锁。
- primary 写入按协商到的协议版本 gate（`primary_supported`）：`ext_data_control_v1` 从 v1 就有 `set_primary_selection`，而 zwlr 的该请求是 `since="2"`，只广告 v1 的旧 wlroots 不能发，否则是越版本请求；不支持时 primary 写入直接返回失败。
- primary source 的生命周期不依赖 `cancelled`：compositor 支持该请求但不支持 primary selection 时会静默忽略，source 永远收不到 `cancelled`，常驻进程会每次写入泄漏一个 proxy + 一份副本；因此下次写入时由我们主动 `destroy` 上一个 primary source（`cancelled` 已回收时全局指针已清空，不会二次释放）。destroy 与新的 set 同批 flush，selection 不会出现可观测的空窗。
- 当 compositor 不支持 data-control 但 `$DISPLAY` 可用时（典型场景如 GNOME on XWayland），自动回退到内部 X11 clipboard 实现：直接通过 Xlib 读写对应的 `CLIPBOARD` 或 `PRIMARY` selection（每次写入 fork 一个只 own 该 selection 的 daemon，失去它时退出），不依赖外部进程。共享构建中，X11 子进程关闭继承的套接字和锁文件描述符，防止延长服务端连接与锁的生命周期。
- 剪贴板为空或内容无文本 mime 时返回空字符串。
