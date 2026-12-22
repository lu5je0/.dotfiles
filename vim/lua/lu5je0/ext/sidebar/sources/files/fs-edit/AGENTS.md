# fs-edit 工作指引

## 适用范围
- `vim/lua/lu5je0/ext/sidebar/sources/files/fs-edit/` 下的批量文件树编辑器。
- 通过将目录渲染成可编辑 buffer，用户编辑文本后保存，diff 计算出 create / delete / move / copy 操作并落盘。
- 相关测试位于 `vim/tests/ext/sidebar/fs_edit_spec.lua`（model 纯逻辑）和 `vim/tests/ext/sidebar/fs_edit_e2e_spec.lua`（真实文件系统 + 真实 buffer）。

## 架构（model 为唯一事实，buffer 是投影）

```
┌────────────── model（唯一事实，session 即 model 表）──────────────┐
│ disk[id]  = { path, name, type, parent, tracked, identity, directory } │
│ nodes[id] = 持久节点（entity / copy），detach 后仍保留供 undo 认领│
│ folds[id] = { id = 目录 ID, items = 本次折叠移走的行 }        │
│ root      = working 树（节点自带 expanded / loaded / children）  │
└──────┬──────────────────────────────────────────────┬───────────┘
  render（展开子树 → 行）                    reconcile（行 → 合并进树）
       ↓                                              ↑
   buffer 文本  ←──────────── 用户编辑 ────────────────┘

保存 = diff(disk, working) → plan_actions 拓扑排序 → confirm → 冲突复查与来源校验 → execute
```

节点三类 `kind`：
- **entity**：`origin == id`，对应磁盘真实条目（`disk[id].tracked = true`）。
- **copy**：临时副本用 `src_id` 保留来源，持久副本有自己的 id，`origin` 指向某个 disk id（yy+p 后 `<CR>` 通过 `mint_copy` 铸造；深拷贝保留子树的未保存编辑，跳过自引用）。
- **create**：无 id 的新建行，瞬态元素，每次 reconcile 从文本重建。

## 模块职责

- `format.lua`：行格式唯一来源。`ID_WIDTH = 6`、`LINE_FMT`、`format_line` / `parse_line`（depth 对奇数缩进向下取整）、`PLACEHOLDER`（o/O 插入的 NBSP）。目录隐藏前缀用 `-` / `+` 表示折叠 / 展开，文件用 `/`；三者等宽。`parse_line` 第五个返回值为展开状态，`/` 行返回 nil。需要节点 ID 时传入 `session.folds`，第六个返回值为折叠版本。
- `model.lua`：核心。`new` / `rebuild`（重扫磁盘并按路径集合恢复展开）/ `mint_disk` / `scan_children` / `reset_children`（递归恢复此前加载过的层级）/ `ensure_loaded` / `mint_copy`；`reconcile`（解析 buffer 行、认领节点、瞬态元素重建）；`diff`（position 驱动：实体节点收集全部出现位置，重复 ID 优先保留原路径、随父目录改名的原条目或同级交换目标。目录优先认领唯一带子行的位置，其余情况持久副本和目录取首次出现，文件取最后一次。子项从最近仍存在的原父目录移动后的路径读取）；`check_dupes` / `has_pending` / `has_hidden_pending` / `deleted_entries` / `render_all` / `expand` / `collapse` / `expanded_paths`。
- `actions.lua` 负责排序、冲突检查和执行。沿每个目标的写入来源识别移动与复制混合的交换环，通过 `.fs-edit-swap-N` 中转。子操作的 `_moved_parent` 标识交换后到达的目录。整目录复制先于源目录内部的写入。无法排序时中止保存。通过已移动的目录链接操作子项时，检查链接是否仍指向原目标。
- `safety.lua` 的 `before` 回溯任意一步前的路径。`verify` 独立检查排序后的计划与工作树是否对应，覆盖隐藏项、未加载的整棵子树以及删除来源。验证过程不读盘。
- `guard.lua` 先运行 `safety.verify`，再用磁盘快照核对根目录、操作来源、已观察的子项和父目录。条目身份取 `lstat` 的设备号、inode、类型和创建时间，目录另存跟随链接后的身份。拒绝破坏有多个视图的目录内容，以及丢失 ID 后可能清空折叠非空目录的同名重建。
- `transaction.lua` 记录本次保存的逆操作。删除推迟到最后，需要腾出名称时先移到同卷私有目录。普通回收保留原路径，暂存后回收使用暂存路径。复制在发布前记录子树清单，回滚只清理未变的本批产物。失败时按相反顺序恢复，遇到外部变化或已不可逆的清理时停止并报告。
- `publish.lua` 在 macOS 使用 `renamex_np`，Linux 使用 `renameat2` 独占目标名。复制先在私有临时目录中执行 `cp -a`，再独占改名。跨设备移动只在复制成功后清理源。
- `render.lua`：装饰层，单入口 `M.refresh(session, buf)`（内部 reconcile + diff 一次，再画 guides/icons/diff signs/[+] 标记）。纯读，不改 buffer 内容，不跑同步外部命令。
- `confirm.lua`：保存前预览。`M.show` **同步阻塞**（浮窗 + `getcharstr`，j/k 可滚动），保证 BufWriteCmd 返回时保存已完成（`:wq` / `:x` 语义正确）。`detect_conflicts` 返回 `(conflicts, missing)`：目标已存在且未被同批腾空 → `[CONFLICT]`；src 磁盘缺失且非同批产物 → `[MISSING]`；任一存在时只能取消。存在性用 `lstat` 检查链接本身；大小写重命名豁免必须确认两种拼写的 device/inode 相同。
- `path_util.lua`：纯字符串路径工具（`strip_slash` / `rel` / `inside` / `iter_ancestors`）。
- `init.lua` 负责打开和复用会话，继承 Sidebar 展开状态，绑定读写事件及操作入口。session 就是 model 表（附加 `buf`/`win`），存在 `sessions[buf]`（`M._sessions` 供测试用）。各模块显式接收 session，不反向引用入口。
- `buffer.lua` 管理 buffer、窗口选项、隐藏编号和延迟刷新，提供当前文本的读取与协调入口。`q` 有未保存修改时确认，`<leader>q` 强制关闭。
- `cursor.lua` 管理文件名边界、光标移动和退格。Visual 预览校正 `nvim.multicursor.cursor`，重放时只校正当前活动端。
- `operator.lua` 用 `g@` 和 `operatorfunc` 统一处理 `d`、`c`、`y`。motion 由 Neovim 解析，按字符的操作仅限同一行的文件名，单行 `cc` 保留 ID，整行复制和删除包含 ID。仅为重复操作符绑定 o 模式映射。离开 buffer 时恢复之前的全局 `operatorfunc`。
- `tree.lua` 处理文件打开、目录开合、插入、粘贴和文件信息。瞬态 copy 目录先 `mint_copy`，再走 model 的 `expand` / `collapse`。替换子树时同步维护 `id_order`。
- `hunks.lua` 负责改动预览和还原。多光标还原使用共享 `guard.preserve`，自下而上处理命中的改动块。
- `storage.lua` 负责保存、重新读取和重建快照。保存执行前通过 `safety.verify`，刷新和保存后都重置 undo 历史。

## 核心不变式

- **折叠不等于删除**：折叠行的定宽编号指向 `folds` 中的不可变记录，嵌套折叠引用已有版本。初始折叠行用原节点 ID，首次加载时保留 `initial_items`。每次 reconcile 先恢复隐藏子树，再追加可见的缩进行，展开只插入隐藏行。瞬态副本重新渲染时用 `src_id` 恢复来源。
- **undo 边界**：同一磁盘快照内，`nodes[]` 保留 detach 节点供 undo 认领。展开状态与子行在同一次 buffer 编辑中更新，undo / redo 同时恢复。保存或显式刷新重建快照时清空 buffer undo 历史并释放折叠记录。保存后仅已校验的幸存项沿用原 ID，其他 ID 在会话内递增，避免寄存器中的旧行认错文件。
- **父目录**：带 ID 的 `A/y` 行保留隐含的 `A`。重写已加载的同名普通目录行时就地协调子项。若旧目录被同级目录替换且仍需读取旧子项，先暂存旧目录，读完再删除。
- **删除只针对 tracked**：`disk[id].tracked` 仅在实体节点进过 working 树时为 true；只用作副本来源的 disk id 永不产生 delete。展开副本时，尚未加载的原实体目录共用这次扫描的列表。缺失子树仅对最外层生成 delete，避免沿目录符号链接删除目标文件。原路径保留的副本及其祖先不能被当作缺失条目。
- **stash 规则**：折叠目录中隐藏的节点被 buffer 其它位置引用时，那些行是 copy，不会把节点从 stash 里撕走（除非折叠被 undo，行回到容器项之内）。
- **copy 的 bulk/展开二态**：copy 目录 `loaded = false` → 单条 `cp -a` bulk copy；`loaded = true`（展开过或深拷贝过）→ `create dir/` + 子节点各自产出 action。
- **reconcile 的展开推断**：`+` 行下的子行是完整列表，可显式删除全部。`-` 行下的缩进行仅为新增项。无显式状态时从子行推断展开。
- **名称编辑**：单行 `cc` 保留隐藏 ID。展开目录上的 `p` 粘贴为首个子项，`P` 粘贴到目录前的同级位置。
- **id_order**：仅用于删除 sign/恢复的邻居锚定；`render_all` 重建、展开/铸造插入、折叠修剪。不参与 diff 决策。
- **fixed-width id 前缀**：`format.ID_WIDTH = 6`，保证 `<C-v>` 视觉块列对齐；改动前确认所有解析点容忍。

## 保存流程（`storage.save`）

1. `reconcile`：buffer 行合并进 working 树。
2. `check_dupes`：同一父路径下重名 → 只能取消。
3. `diff`：working 树 vs disk 快照 → create/delete/move/copy。
4. `add_implicit_creates`：为 move/copy 目标补齐缺失父目录。
5. `confirm.show` 同步阻塞预览（`plan_actions` 检出环则直接中止）。
6. 预览和 `execute_actions` 共用 `actions.detect_conflicts`，按排序结果逐步回溯路径，检查父目录移动携带的文件和已腾空的名称。保存入口传入 `guard.check` 验证实际执行顺序和磁盘身份，冲突或校验失败时整批不写入。
7. 创建文件用独占打开。执行失败时保留 buffer 与 modified，不重建快照。磁盘事务成功后才改名或关闭相关 buffer，然后 `rebuild`（按展开路径和目标祖先恢复展开）→ `render_all` 重渲染并清空旧 undo 历史。整个流程在 BufWriteCmd 内同步完成。

## 修改约定

- **改 `reconcile` / `diff` / `resolve_occurrences`**：运行 `fs_edit_spec.lua` 和 `fs_edit_e2e_spec.lua`。移动/复制的身份判定和折叠保留规则在 `diff` 的 position 决策和 `resolve_occurrences` 中保持一致。
- **render 里禁止同步外部命令**：`render.refresh` 在 `on_lines` 回调里高频触发。
- **新增 keymap**：操作入口在 `M.open` 绑定，光标和操作符映射分别由 `cursor.attach(buf)` 和 `operator.attach(buf)` 安装。统一使用 `{ buffer = buf, nowait = true }`，别用全局映射。
- **多字节字符**：修改 `config.files.folder_icons`、devicon 等 Nerd Font 字符后检查 diff，确认字符完整。
- 测试可依赖的稳定入口：`fs_edit._sessions[buf]`（session 即 model）、`model.reconcile/diff/check_dupes/has_pending/has_hidden_pending/rebuild`、`actions.plan_actions/execute_actions/add_implicit_creates`、`confirm.detect_conflicts`。

## 回归测试

- 修复文件操作或 undo 行为时，按影响范围补充能复现问题的回归用例。
- e2e 测试通过 `fs_edit.open_dir` → 编辑 buffer → `do_enter` / `do_save` 验证磁盘状态；纯算法用例放在 model 测试中。
- `fs_edit_random.lua` 由 e2e 加载，以独立的路径和内容清单核对每次保存。依赖环被拒时验证磁盘与上次保存完全一致，单独统计。可用 `FS_EDIT_SEED=2000 FS_EDIT_CASES=300` 指定起始种子和每组序列数。
- `fs_edit_exhaustive_spec.lua` 对四个文件位置穷举，正向模拟每一步，比较回溯结果和最终内容。归纳论证及适用边界见 `vim/tests/ext/sidebar/fs_edit_proof.md`。在 `vim/` 运行 `uv run tests/ext/sidebar/fs_edit_proof.py` 检查 Z3 引理，并由 `fs_edit_proof.lua` 提供真实 Lua 查询结果供比对。

## 测试入口

- model 纯逻辑单测：`cd vim && nvim --headless -u NONE -l tests/ext/sidebar/fs_edit_spec.lua`
- 端到端：`cd vim && nvim --headless -u NONE -l tests/ext/sidebar/fs_edit_e2e_spec.lua`
- 全部 sidebar 测试：`cd vim && ./tests/run-tests.sh`
