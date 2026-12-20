# Multicursor

- `init.lua` 注册按键并管理会话，`guard.lua` 保护批量编辑，`gitsigns.lua` 和 `diff-base.lua` 提供 Git 恢复映射的适配。
- `ext-config.lua` 在启动时初始化多光标。通过 `nvim.multicursor` 命名空间的 extmark 添加光标。
- `kitty.lua` 在包装 `mc.enable` 前给原生 Kitty `coords()` 单独修正 fs-edit 的隐藏 ID 列宽。升级 Neovim 时用 `keys_spec.lua` 核对协议坐标；上游处理 syntax conceal 后移除此补丁。
- 原生 cursor 使用 normal-mode 语义。`<C-n>`、`<M-n>`、`\A` 完成后开启 follow。添加、移动和清除 cursor 通过 `scheduled` 按输入顺序在 typed CmdAtom 结束后执行，避免 LHS replay 级联。回调执行时读取当前位置，切换窗口或 buffer 后放弃。移动 primary 前用 `2q=` 关闭 follow，完成后用 `1q=` 恢复。
- `<C-n>` 连按复用首次 pattern，`<C-n>` / `\A` 同时写入 `@/` 和 `session_patterns`；保留整词边界，不能随光标变化重新取词。
- x-mode 回调通过 `vim.fn.mode()` 判断选区类型，不能依赖此时为空的 `visualmode()`；退出选区后显式使用左上角位置。
- `<C-l>`、`<C-p>`、`<C-x>` 仅在会话中挂 buffer-local 映射，结束时恢复原映射。比较 `nvim_buf_get_keymap()` 的 lhs 时处理大小写和 `<leader>` 展开。
- 不在正在执行的映射回调里卸载自身；先保存待恢复状态，由 scheduled `sync_cl_map` 重判 `mc.active()` 后处理。清 namespace 后等待一拍再开始下一次测试。
- 系统剪贴板粘贴保持全局 `<leader>p` / `<leader>P` 的 `"*p` / `"*P` 字符串映射；隐式 clipboard 或 Lua 函数代理会导致只有 primary 生效。
- gitsigns / DiffBase 的普通模式 `<leader>gu` 通过共享 `preserve(action)` 获取会话中所有光标的行号，去重后从下往上还原命中的 hunks。Gitsigns 适配层使用插件的比较基准和 diff 函数重新计算当前 hunks，避免读取尚未刷新的 signs。
- DiffBase 的 `<leader>gu` 对每个光标优先恢复未暂存 hunk；其余光标按暂存快照中的对应行取消暂存，保留 buffer 正文。
- 受保护的同步或异步编辑必须调用 `done(err)`；保护层修正 cursor 位置并恢复 follow，通过 session hooks 保存/恢复 pattern，且不得在用户取消会话后重新创建光标。
- 不在 `ModeChanged` 中切换 `showcmd`，避免暴露原生 cursor 的重画中间态。

## 测试

- 测试位于 `vim/tests/ext/multicursor/`，由 `vim/tests/run-tests.sh` 运行。
- 原生 multicursor 测试的外层和子进程都需要支持原生 multicursor。使用 `nvim_input()` 发送真实按键以覆盖 typed CmdAtom 行为。
