# Neovim

- 最低版本为 Neovim 0.13。Lua 格式遵循 `stylua.toml`。
- 修改前读子目录的 `AGENTS.md`。涉及剪贴板、IME 或桥接二进制时也读 `module/tui-bridge/AGENTS.md`。

## 配置入口

- `lua/lu5je0/plugins.lua` 声明第三方插件。`ext-config.lua` 声明本地扩展，由 `ext/loader.lua` 按键、命令或事件懒加载。插件 `keys` 使用完整按键，裸 `<leader>` 会抢占 which-key 的触发器。
- `options.lua`、`keymaps.lua`、`autocmds.lua` 和 `commands.lua` 管理全局编辑行为。共享代码放 `core/`，文件类型定制放 `ftplugin/` 或 `after/`。改 LSP 时同时看 `lsp/` 和 `core/lsp.lua`。`nixd` 由 `nix/common/packages.nix` 安装，Neovim 检查 PATH 后启用。
- `ftplugin/markdown.lua` 和 `ftplugin/lua.lua` 直接调用 `lazy.load`，避免重放 `FileType`。Lua 加载后显式将 colorizer 挂到当前 buffer，colorizer 的 spec `ft` 排除 Lua。render-markdown 和 lazydev 按需加载，Snacks 保留 `VeryLazy`。
- 改插件来源或版本时检查 `lazy-lock.json`。`ext/lazy_patch.lua` 在 `lazy.setup()` 前注册，按内容哈希生成补丁缓存并通过 `package.preload` 加载。补丁存 `patches/`，只修改现有 `lua/**/*.lua`，保留插件工作树。`:LazyApplyPatch` 准备缓存后需重启。`lazy-restore.sh` 恢复锁定版本并更新 parser。
- Glance 仅当全部回复都是 nixd 的 `unknown node type for definition` 时静默。

## 扩展约束

- `zC` 递归收起当前折叠及子折叠，保留外层和旁支，光标留在折叠起始行。Sidebar 在树上采用相同行为。
- `ext/document-preview/` 用本地 HTTP 服务同步 Markdown 和 PlantUML。默认依次尝试图片分屏、`terminal-browser`、系统浏览器，可显式传 `split`、`terminal`、`browser`。在本机 pico 中，显式终端预览用 `pico split right --keep-focus --wait` 直接启动 `terminal-browser`，停止预览时结束对应的临时窗格。链接提示仅用于浏览器预览。图片分屏用 Chromium 和 `vim.ui.img`，浏览器路径由 `g:document_preview_chromium` 指定。浮窗移动时复用截图并更新掩码，关闭源 buffer、预览 buffer 或预览窗口时停止分屏预览。
- `:Pastify` 和 `:PastifyAfter` 将图片保存到文档旁的 `assets/images/`，纯文本直接粘贴。Kitty 使用 OSC 5522 读取图片和文本，其他 SSH 终端使用 OSC 52 读取文本。
- 状态栏只查询已加载的 navic / DiffBase。未命名 buffer 读 `winbar.state`，navic attach 需独立 augroup。Winbar 和 Sidebar Buffers 各自监听 `OptionSet modified`。改 buffer 名称映射时同时检查 Sidebar、Winbar 和 time-machine。
- `ext/terminal/` 管理终端面板。`send_to_terminal()` 的 `go_back = 1` 保留调用窗口焦点，Lazygit 使用独立浮窗。

## TUI Bridge

- `lib/` 中的 native 资源由 `core/native.lua` 按平台解析。剪贴板入口在 `ext/clipboard/`，SSH 用 OSC 52，macOS 用 FFI，Linux 和 WSL 用 tui-bridge。`+` 在启动和 `FocusGained` 更新缓存，`*` 每次实时读取，`core/clipboard.lua` 只写 `+`。
- IME 入口在 `ext/ime/`。Pico、Kitty 和 tmux 走 OSC 1337，`ime_enabled` 的值是 ASCII `0` 或 `1` 的 Base64 编码。挂起和退出时先发 `ime_enabled=MQ==` 解除暂停，再发 Pico 的 `ime_mode=ZW4=`（`en`）请求英文。OSC 后端不为 IME 准备或调用 tui-bridge，本地和 SSH 一致。tmux 对两条报文分别做 DCS 透传。其他宿主沿用 macOS XkbSwitchLib 或 Linux / WSL 的 tui-bridge。临时输入界面用 `set_typing_context(name, active)`。
- tmux 中的 OSC 需走 passthrough，内层 ESC 加倍，依赖 `allow-passthrough on`。
- 本机 Linux 的剪贴板与 IME 共用 `ext/tui-bridge/tui-bridge.lua` 的异步管道，优先直连 `$XDG_RUNTIME_DIR/tui-bridge/socket`，由 systemd 用户 socket 激活服务。macOS 使用 ~/.local/state/tui-bridge/socket。本地套接字不可用时异步调用 --ensure，Nix 版使用用户服务，独立版启动脱离终端的共享进程。断线立即结束等待中的请求，已发送的请求不重放。SSH 和 WSL 不连接本地套接字。
- 安装器读取 `module/tui-bridge/VERSION`。Nix 通过包管理器提供 helper，其他环境在对应后端需要时才下载，校验版本和 SHA-256 后原子替换。`singleton()` 在 `on_ready()` 后接管，IME 就绪后调用 `resync()`。

## 测试

- 默认不启用 `verify-neovim-tmux`。按键映射、光标定位、折叠和窗口切换优先用 headless spec 验证。仅在用户明确要求 tmux 或 TUI 实测，或确认自动化测试无法覆盖必要的终端行为时使用该技能。
- 开发中优先跑受影响的 spec，例如 `cd vim && nvim --headless -u NONE -i NONE -n -l tests/ext/paste-image_spec.lua`。开发结束后再用 `cd vim && ./tests/run-tests.sh` 跑全量。默认四路并行，`NVIM_TEST_JOBS=1` 可串行排查。Cron 由 LuaJIT 在 UTC 时区运行。
- 运行中的输出按 spec 分组。全量结束后在控制台列出各 spec 的状态、耗时和总计。有失败时返回非零退出码。
- 全量测试清除 `WAYLAND_DISPLAY` 和 `DISPLAY`。测试复制或粘贴时，在实际执行操作的 Neovim 子进程内设置内存剪贴板，单独运行 spec 时也要隔离系统剪贴板。
- 测试放在 `tests/` 的对应模块目录。新增独立逻辑时补回归测试，改懒加载时验证首次触发。启动检查用 `cd vim && nvim --headless '+qa'`。
- 子进程隔离配置、状态、swap 和 shada。测试真实插件时禁用自动安装和更新，保留插件工作树。which-key 首次触发用 pty TUI、`--listen` 和 RPC。补丁需验证声明、缓存和实际加载。平台改动记录验证范围。
