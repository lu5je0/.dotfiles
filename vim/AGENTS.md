# Neovim 配置工作指引

## 范围与维护

- 适用于 `vim/`；修改子目录前阅读其中的 `AGENTS.md`，跨目录联动时同时阅读对应说明。
- 运行环境最低为 Neovim 0.13。
- 修改本文声明的结构、约束、加载方式或验证入口时同步更新本文，只记录当前行为和必要的设计原因。
- 保持模块边界与懒加载方式，优先做最小改动；Lua 格式遵循 `stylua.toml`。
- 涉及桥接协议、IME、剪贴板或二进制同步时，同时检查仓库根目录的 `module/tui-bridge/AGENTS.md`。

## 结构与装配

- `lua/lu5je0/plugins.lua` 集中声明第三方插件、依赖、补丁与插件级配置；`ext/` 放本地扩展、独立工具与第三方插件适配。
- `ext-config.lua` 声明本地扩展，由 `ext/loader.lua` 按 `keys`、`cmd`、`event` 代理首次加载并回放操作。
- `core/` 放共享能力，`lang/` 放轻量函数；新功能通过明确的装配入口接入。
- 文件类型定制放在 `ftplugin/`、`after/` 等运行时目录；LSP 修改同时检查 `lsp/` 和 `core/lsp.lua`。
- `lib/` 的 native 资源按平台组织，通过 `core/native.lua` 解析；调整位置时检查外部消费脚本和构建同步逻辑。

## 插件加载与补丁

- 基础编辑行为放在 `options.lua`、`keymaps.lua`、`autocmds.lua`、`commands.lua`；第三方插件行为优先放在对应 spec 或适配文件中。
- 普通模式 `zC` 递归收起当前折叠及其子折叠，保留外层和旁支的开合状态，光标停在当前折叠的起始行。Sidebar 用 buffer-local 映射对树节点提供同样的操作。
- Markdown 依赖由 `ftplugin/markdown.lua` 直接调用 `lazy.load`，避免 lazy 的 `FileType` 重放重复初始化语法。render-markdown 保持 `lazy = true`，Snacks 保留供其他功能使用的 `VeryLazy`。
- 文档预览由 `ext/document-preview/` 提供。Node.js 在 `127.0.0.1` 的动态端口上提供 HTTP 页面和源码更新，浏览器用随仓库提供的资源渲染 Markdown、`plantuml` 代码块和独立 PlantUML 文件。浏览器平滑对齐 Neovim 可视区的中线，光标到末行时滚到页面底部。
- `:DocumentPreview` 依次尝试 Neovim 图片分屏、`terminal-browser`、系统浏览器。可传 `split`、`terminal` 或 `browser` 指定方式。图片分屏使用无头 Chromium，以终端单元格设置网页逻辑尺寸和 PNG 像素密度，通过 `vim.ui.img` 显示；可用 `g:document_preview_chromium` 指定浏览器。
- 文档图片分屏会在与 Neovim 浮窗重叠的区域留出透明像素。仅浮窗位置变化时，复用当前截图。
- 通过 Kitty SSH TUI 预览 Markdown 时，Kitty 在客户端开右分屏，分屏进程建立同端口的 SSH 本地转发并运行 `terminal-browser`。SSH 目标取自当前连接，跳板在 `ext-config.lua` 的 `ssh_jumps` 按服务端地址配置。分屏退出后关闭它建立的转发。
- Lua 依赖由 `ftplugin/lua.lua` 直接加载 lazydev 和 colorizer，并显式挂载 colorizer 到当前 buffer，避免错过正在派发的 `FileType`。lazydev 保持 `lazy = true`；colorizer 的配置仍包含 Lua，但 spec 的 `ft` 排除 Lua，其他文件类型保持按需加载。
- 插件 spec 的 `keys` 不得使用裸 `<leader>`：lazy 代理会占用该键，阻止 which-key 安装触发器；使用实际功能键，如 `<leader>ff`。
- 改插件版本、来源或锁定策略时检查 `lazy-lock.json`；仅在必要时调整 `disabled_plugins`，它直接改变运行时插件集合。
- `nixd` 由 Nix 的 `nix/common/packages.nix` 安装，不经 Mason；`core/lsp.lua` 检查 PATH 后启用，配置在 `lsp/nixd.lua`。
- 补丁文件放在 `patches/`，与 spec 的 `patches` 声明同步维护；只支持修改现有 `lua/**/*.lua` 模块，不支持增删、重命名模块或修改其他运行时文件。
- `ext/lazy_patch.lua` 在 `lazy.setup()` 前注册，通过 `LazyPlugins` 读取解析后的 spec 和插件目录，再用 `package.preload` 覆盖模块，保留首次加载与配置语义。
- 首次 require 时复制受影响源码，在 `stdpath('cache')/lazy-patches/<内容哈希>/` 应用补丁；哈希包含源码、插件目录和补丁内容，暖缓存不调用 Git。生成使用临时目录并原子发布，应用或语法检查失败直接报错，不回退原模块、不修改插件工作树。
- `:LazyApplyPatch` 主动准备缓存但不热重载；修改补丁后重启 Neovim。恢复版本用 `Lazy restore`；根目录 `lazy-restore.sh` 使用阻塞的 `Lazy! restore` 后更新 parser。
- Glance 补丁仅静默 nixd 的 `unknown node type for definition`；只有全部客户端响应均为该错误时才跳过 `No definitions found`，其他错误、空结果和正常结果保留原行为。

## Multicursor

- 多光标的实现和 Git 适配集中在 `lua/lu5je0/ext/multicursor/`，维护约束见该目录的 `AGENTS.md`。

## Winbar 与共享状态

- 状态栏仅查询已加载的 navic / DiffBase，未命名 buffer 从 `winbar.state` 读取名称，避免重复 setup；navic 的 `LspAttach` 监听需使用独立 augroup，确保首次懒加载时事件能回放。
- 修改窗口标签时先读 `lua/lu5je0/ext/winbar/AGENTS.md`；高亮、拖动、截断和关闭 buffer 的约束集中在该文件。
- 调整 buffer 名称映射或 `core/buffers.lua` 时检查 sidebar、winbar、time-machine 的消费方。
- Winbar 与 Sidebar Buffers 页各自通过 `OptionSet`（`pattern = 'modified'`）刷新修改标记，覆盖编辑和显式设置。此事件延迟派发，单独注册。

## 终端

- `ext/terminal/init.lua` 是终端扩展入口，由本地扩展加载器装配。终端目录内管理 shell 会话、面板、winbar、命令和映射。`<D-i>` 隐藏或恢复面板。在终端面板内，`<C-w>c` 新开标签，`<C-w>n` / `<C-w>p` 循环切到下一页 / 上一页，`<C-w>1` 到 `<C-w>9` 按标签栏上的编号切换到已有标签。浮窗与分屏的标签栏都支持鼠标操作。
- 标签切换共用一个终端窗口。只有多个标签时才显示终端 winbar，复用编辑器 winbar 的配色。通用 winbar 刷新跳过当前由终端管理的窗口。Lazygit 使用独立浮窗。
- `send_to_terminal()` 将选区、运行命令和文件树操作发到当前 shell 标签。`go_back = 1` 在分屏中保留调用窗口焦点。保留 `:ToggleTerm` 与 `:TermExec cmd=…` 入口。

## 平台与 TUI Bridge

- 剪贴板入口为 `ext/clipboard/init.lua`：SSH 使用 OSC52，macOS 使用 FFI，WSL / Linux 桌面使用 native tui-bridge。
- `:Pastify` 和 `:PastifyAfter` 由 `ext/paste-image/` 懒加载。图片保存为文档目录下 `assets/images/` 中的 PNG，并插入链接；纯文本直接粘贴。Kitty TUI 使用 OSC 5522（含 SSH），其他 SSH 终端通过 OSC 52 读取文本。
- tui-bridge 的 `+` 是 CLIPBOARD，仅在启动 / FocusGained 同步缓存；`*` 是 primary selection，每次实时读写、不得复用缓存。`core/clipboard.lua` 的 `M.set` 只写 `+`，避免覆盖外部鼠标选区。
- IME 入口为 `ext/ime/init.lua`：macOS 使用 XkbSwitchLib，WSL / 非 SSH 的 Linux 桌面使用 tui-bridge；`TERM=xterm-kitty` 优先使用 OSC，未匹配环境和 Linux SSH 也回退 OSC。
- IME 按模式、输入上下文和焦点/窗口事件同步，不监听手动切换；临时输入 UI 使用 `set_typing_context(name, active)`，避免 preview 切窗时误关 IME。
- IME 在 `VimLeavePre` 无条件请求英文并停止后续状态同步：macOS / Linux / WSL 统一用 detached tui-bridge 单次请求；macOS 日常模式切换仍用 XkbSwitchLib。退出不等待切换结果、不安装依赖；macOS 与本地 kitty 在 IME setup 时异步准备 helper。OSC 向宿主发送 `normal`；kitty 必须先发送 `insert` 解除 IME bypass，再由本地异步后端切英文，SSH 下 kitty 只能解除 bypass，无法切换远端不可访问的宿主输入源。
- OSC 在 tmux 中需包装为 passthrough 序列并加倍内层 ESC，依赖 `tmux/tmux.conf` 的 `allow-passthrough on`；`zsh/vi-im-switch.zsh` 使用相同包装。
- installer 读取 `module/tui-bridge/VERSION`；原生 macOS / Linux 优先校验并使用 PATH 中的 helper（含 Nix 安装）。存在 `/nix/store` 目录即视为 Nix 环境，helper 缺失或版本不符时仅提示通过 Nix 安装或更新，`:TuiBridgeInstall` 也不下载；其他环境保留自动下载到 `~/.local/bin/tui-bridge`，不修改包管理器目录。支持 macOS、Linux x86_64/aarch64 和 WSL x86_64；WSL 使用 Windows 产物，Linux arm64 映射为 aarch64。
- 仅启用需要 helper 的后端（含 macOS / 本地 kitty 的退出切换）、实际调用或执行 `:TuiBridgeInstall` 时安装，加载模块与退出不下载；版本检查、下载和校验均异步，校验 SHA256 与 `--version` 后原子替换，安装锁协调多进程。
- `singleton()` 只返回对象，`on_ready()` 后才接管剪贴板与 IME，未就绪时不重放请求；IME 就绪后调用 `resync()`。
- WezTerm 共用版本声明；macOS 优先查找 PATH，再使用 `~/.local/bin/tui-bridge`，Windows 端通过 `wslpath -w` 定位默认 WSL 发行版中的安装，仅检查版本、不负责下载。

## 测试与验证

- 最小启动检查：`cd vim && nvim --headless '+qa'`。
- 测试放在 `tests/`，目录对应 `lua/lu5je0/` 中的模块，辅助代码、数据和性能脚本放在对应测试旁。
- `cd vim && ./tests/run-tests.sh` 自动运行 `tests/` 下的所有 `*_spec.lua`。Cron 用 LuaJIT 和 UTC 时区运行，其余用 headless Neovim。
- 新增具备稳定输入输出的独立 Lua 功能时补测试；修改懒加载模块至少验证一次对应命令、按键或事件的首次加载路径。
- 子进程测试隔离配置、状态、swap 和 shada；使用真实插件时禁用自动安装/更新，不修改插件工作树。
- which-key 的首次触发测试使用 pty TUI + `--listen` / RPC，确保 `UIEnter` 和 `VeryLazy` 执行；鼠标与 winbar UI 测试的要求见局部说明。
- 补丁验证同时检查声明、缓存生成和实际加载行为；平台改动需注明已验证和未验证的平台。
