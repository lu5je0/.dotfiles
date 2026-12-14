# tui-bridge API

## 维护约定
- 如果 agent 修改了 `tui-bridge` 的协议、事件格式、平台行为、构建流程，或 Neovim 侧接入位置，必须同步更新本文件。
- 如果任务同时涉及 Neovim 配置，需同时阅读 `vim/AGENTS.md`。

## 总览

### 架构
- `tui-bridge.c`: 平台无关的协议层，只负责 JSON 请求解析、顶层请求校验与响应输出。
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
- 交互模式: `tui-bridge -i`
- 单次调用: `tui-bridge -j '<json>'`
- 版本号: `tui-bridge --version`，输出 `VERSION` 文件中的 `x.y.z`；不初始化平台功能。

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
- `CLIPBOARD_FAILED`: 剪贴板调用失败。

## IME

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
  - Linux: `params.restore` 优先，否则用进程内 `normal` 保存的状态。目标是 `ime` 时将当前 Rime 或 WeTypeX 引擎切回中文，目标是 `ascii` 时不改变当前状态。

3. `ime.watch`
- 请求：`{"id":3,"module":"ime","method":"watch","params":{"enable":true}}`
- 结果：空对象 `{}`
- 说明：
  - 需要在交互模式 (`-i`) 下使用。
  - macOS: 监听输入源变化，并主动推送输入源变更事件。
  - Windows: 监听前台窗口中文输入法内部中/英文状态变化，并主动推送状态变更事件。当前实现基于轮询前台窗口 IME 状态，而不是系统级输入源通知。
  - Linux: 独立线程每 200ms 轮询当前 Rime 或 WeTypeX 引擎的 `IsAsciiMode`，语言改变时推送事件。

Neovim 的 IME 适配层只调用 `normal` / `insert`，不提供 keeper、`watch` 或事件订阅接口；上述原生监听 API 仍保留。

Neovim 退出时，macOS / Linux / WSL 使用已安装 helper 的 detached `-j` 单次 `ime.normal`，stdio 关闭且不等待响应；macOS 日常模式切换仍用 XkbSwitchLib。macOS / 本地 kitty 在 IME setup 时异步准备 helper，退出时缺失则跳过。OSC 宿主通过 `normal` 切英文；kitty 先解除 IME bypass 再调用本地异步后端，SSH kitty 仅能解除 bypass。WeTypeX 切到内部英文后仍处于激活状态，shell 可继续用 Shift 切回中文。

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
- `clipboard.input` 写入后由 tui-bridge 进程本身持有 selection 并响应其他应用的粘贴请求，因此 **`-j` 单次模式写入的内容会随进程退出而失效**；Linux 下剪贴板写入需要 `-i` 常驻进程（Neovim 侧正是 `-i`）。读取不受此限制。
- regular 与 primary 各自一套状态（source / text 副本 / offer），互不影响；一个 source 也只能支撑一个 selection。读取时如果当前就是我们自己持有该 selection，直接返回本地副本；否则从最新的 offer `receive`。不能改成读自己的 offer：发 `send` 和读管道是同一个线程，会死锁。
- primary 写入按协商到的协议版本 gate（`primary_supported`）：`ext_data_control_v1` 从 v1 就有 `set_primary_selection`，而 zwlr 的该请求是 `since="2"`，只广告 v1 的旧 wlroots 不能发，否则是越版本请求；不支持时 primary 写入直接返回失败。
- primary source 的生命周期不依赖 `cancelled`：compositor 支持该请求但不支持 primary selection 时会静默忽略，source 永远收不到 `cancelled`，常驻进程会每次写入泄漏一个 proxy + 一份副本；因此下次写入时由我们主动 `destroy` 上一个 primary source（`cancelled` 已回收时全局指针已清空，不会二次释放）。destroy 与新的 set 同批 flush，selection 不会出现可观测的空窗。
- 当 compositor 不支持 data-control 但 `$DISPLAY` 可用时（典型场景如 GNOME on XWayland），自动回退到内部 X11 clipboard 实现：直接通过 Xlib 读写对应的 `CLIPBOARD` 或 `PRIMARY` selection（每次写入 fork 一个只 own 该 selection 的 daemon，失去它时退出），不依赖外部进程。
- 剪贴板为空或内容无文本 mime 时返回空字符串。
