-- multicursor 原生按键适配测试（仅 Neovim 0.13+）。
-- Usage: cd vim && nvim --headless -u NONE -l tests/ext/multicursor/keys_spec.lua
--
-- NVIM_TEST_BIN 可指定子进程使用的 Neovim 0.13 二进制。
--
-- 为什么用 RPC 子进程而不是直接在当前 nvim 内测：
--   multicursor 的 CmdAtom / follow-mode 只在「真实按键」路径上才被捕获，
--   vim.api.nvim_feedkeys(..., 'x') 在脚本里不会走 typed 路径，行为不可靠。
--   所以这里起一个 --embed 的子 Neovim，用 nvim_input() 发真实按键。

local function nvim_bin()
  if vim.env.NVIM_TEST_BIN and vim.env.NVIM_TEST_BIN ~= '' then
    return vim.env.NVIM_TEST_BIN
  end
  return vim.v.progpath
end

local rtp = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h:h')
local input = dofile(rtp .. '/tests/ext/multicursor/input.lua')

local chan = vim.fn.jobstart({ nvim_bin(), '--embed', '--headless', '-u', 'NONE', '-i', 'NONE', '-n', '--cmd', 'set rtp+=' .. rtp }, { rpc = true })
if chan <= 0 then
  print('FAIL: could not start embedded nvim')
  os.exit(1)
end

local function req(method, ...)
  return vim.rpcrequest(chan, method, ...)
end

local function lua(code)
  return req('nvim_exec_lua', code, {})
end

local function feed(keys)
  input.feed(chan, keys)
end

local function esc()
  feed(vim.api.nvim_replace_termcodes('<Esc>', true, false, true))
end

local function setup()
  lua([[vim.g.mapleader = ','; require('lu5je0.ext.multicursor').setup()]])
end

--- Resets mode, buffer contents, cursors, and follow-mode.
--- 注意：必须先把模式归零（上一个用例可能停在 extend/follow 状态）。
local function reset(buf_lines, cursor)
  feed(vim.api.nvim_replace_termcodes('<Esc>', true, false, true))
  lua(([[
      vim.api.nvim_buf_clear_namespace(0, vim.api.nvim_create_namespace('nvim.multicursor'), 0, -1)
      pcall(vim.cmd, 'normal! 2q=')
      vim.api.nvim_buf_set_lines(0, 0, -1, true, %s)
      vim.api.nvim_win_set_cursor(0, %s)
    ]]):format(buf_lines, cursor))
  input.settle(chan)
end

local function marks()
  return lua([[
    local ns = vim.api.nvim_create_namespace('nvim.multicursor')
    local out = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {})) do
      out[#out + 1] = (m[2] + 1) .. ':' .. m[3]
    end
    return table.concat(out, ',')
  ]])
end

local function lines()
  return lua([[return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, true), '|')]])
end

local function mode()
  return lua('return vim.fn.mode()')
end

local function cursor()
  return lua('return vim.inspect(vim.api.nvim_win_get_cursor(0))')
end

local passed, failed = 0, 0

local function group(name)
  print('\n' .. name)
end

local function run(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
    print('  ok   ' .. name)
  else
    failed = failed + 1
    print('  FAIL ' .. name .. '\n       ' .. tostring(err))
  end
end

local function assert_eq(actual, expected, msg)
  if actual ~= expected then
    error(('%s\n       actual:   %s\n       expected: %s'):format(msg or 'mismatch', vim.inspect(actual), vim.inspect(expected)), 2)
  end
end

setup()

-- ============================================================================
group('<C-n>：加下一个匹配 + normal-mode cursor + follow-mode')
-- ============================================================================

run('<C-n> 在 normal 模式逐个追加 cursor，并能同时编辑和撤销', function()
  reset([[{'foo bar','foo bar','foo bar','foo bar'}]], '{1, 0}')
  feed('<C-n>')
  assert_eq(marks(), '1:0', 'first press keeps original position')
  assert_eq(mode(), 'n', 'should stay in normal mode after <C-n>')
  feed('<C-n>')
  assert_eq(marks(), '1:0,2:0', 'second press is additive')
  feed('<C-n>')
  assert_eq(marks(), '1:0,2:0,3:0', 'third press is additive')
  feed('rZ')
  assert_eq(lines(), 'Zoo bar|Zoo bar|Zoo bar|Zoo bar')
  feed('u')
  assert_eq(lines(), 'foo bar|foo bar|foo bar|foo bar', 'undo is atomic')
end)

run('<C-n> 光标停在词中间/词尾时 cursor 仍落在词首', function()
  -- 回归：之前直接用 nvim_win_get_cursor() 留 cursor，`f|oo` 会留下 1:1。
  -- cursor 应落在整词第一个字符。
  reset([[{'foo bar','foo baz'}]], '{1, 1}')
  feed('<C-n>')
  assert_eq(marks(), '1:0', 'mid-word cursor must snap to the word start')
  assert_eq(cursor(), '{ 2, 0 }')

  reset([[{'foo bar','foo baz'}]], '{1, 2}')
  feed('<C-n>')
  assert_eq(marks(), '1:0', 'last-char cursor must snap to the word start')

  reset([[{'x foo y','x foo z'}]], '{1, 3}')
  feed('<C-n>')
  assert_eq(marks(), '1:2', 'word start must be found at a non-zero column')
  assert_eq(cursor(), '{ 2, 2 }')

  -- 词首再按不能倒退（幂等）
  reset([[{'foo bar','foo baz'}]], '{1, 0}')
  feed('<C-n>')
  assert_eq(marks(), '1:0')
end)

run('<C-n> 连按保持首次的整词 pattern', function()
  reset([[{'vim one','vim nvim','vim three'}]], '{1, 0}')
  feed('<C-n>')
  feed('<C-n>')
  assert_eq(marks(), '1:0,2:0', 'nvim suffix must not be selected')
  assert_eq(cursor(), '{ 3, 0 }', 'primary should advance to the third standalone vim')
  assert_eq(lua([[return vim.fn.getreg('/')]]), '\\<vim\\>', 'whole-word pattern must stay unchanged')
end)

-- normal-mode + follow 下若不 schedule，mapping 会被 LHS replay，cursor 数量指数增长。
run('<C-n> 连按多次不会指数增长（无重入级联）', function()
  -- 6 个匹配，5 次按压刚好得到 5 个额外 cursor；第 2、4、6 行的匹配在行中（列不是 0）。
  reset([[{'lu5je0.a','x lu5je0.b','lu5je0.c','x lu5je0.d','lu5je0.e','x lu5je0.f'}]], '{1, 0}')
  for i = 1, 5 do
    if i == 3 then
      esc()
      assert_eq(mode(), 'n', 'back to normal')
      assert_eq(lua('return vim.bo.follow'), true, 'follow stays enabled')
    end
    feed('<C-n>')
    assert_eq(#vim.split(marks(), ',', { plain = true }), i, ('after %d presses: exactly %d cursors'):format(i, i))
  end
  assert_eq(marks(), '1:0,2:2,3:0,4:2,5:0')
  -- 第 5 次按压后 primary 已到第 6 个匹配，但尚未为它留下锚点；ciw 时 primary 也会被编辑。
  feed('ciwZ')
  esc()
  assert_eq(lines(), 'Z.a|x Z.b|Z.c|x Z.d|Z.e|x Z.f')
end)

run('同一批输入中的连续按键都从上一次的位置继续', function()
  reset([[{'foo one','foo two','foo three','foo four'}]], '{1, 0}')
  feed('<C-n><C-n><C-n>')
  assert_eq(marks(), '1:0,2:0,3:0')
  assert_eq(cursor(), '{ 4, 0 }')
  feed('ciwBAR<Esc>')
  assert_eq(lines(), 'BAR one|BAR two|BAR three|BAR four')

  reset([[{'abc','def','ghi'}]], '{1, 1}')
  feed('<M-n><M-n>')
  assert_eq(marks(), '1:1,2:1')
  assert_eq(cursor(), '{ 3, 1 }')
end)

run('同一批输入末尾的 <C-l> 清除已排队的新增光标', function()
  reset([[{'foo one','foo two','foo three'}]], '{1, 0}')
  feed('<C-n>')
  feed('<C-n><C-l>')
  assert_eq(marks(), '')
  assert_eq(cursor(), '{ 3, 0 }')
  assert_eq(lua('return vim.bo.follow'), false)
end)

run('c 后 undo 保留 primary cursor', function()
  reset([[{'vim one','vim two','vim three'}]], '{1, 0}')
  feed('<C-n>')
  feed('<C-n>')
  feed('ciwtest')
  esc()
  assert_eq(lines(), 'test one|test two|test three')
  feed('u')
  assert_eq(lines(), 'vim one|vim two|vim three')
  assert_eq(marks(), '1:0,2:0', 'anchors should be restored')
  assert_eq(cursor(), '{ 3, 0 }', 'primary should return to the third region')
  feed('rZ')
  assert_eq(lines(), 'Zim one|Zim two|Zim three', 'all three cursors must remain active')
end)

run('I 可以在每个 cursor 所在行首插入', function()
  reset([[{'one x','one x'}]], '{1, 0}')
  feed('<C-n>')
  feed('I# ')
  esc()
  assert_eq(lines(), '# one x|# one x')
end)

run('<C-n> 开启 follow-mode：w 会级联', function()
  reset([[{'aa bb','aa bb','aa bb'}]], '{1, 0}')
  feed('<C-n>')
  feed('<C-n>')
  assert_eq(mode(), 'n')
  feed('w')
  assert_eq(marks(), '1:3,2:3')
end)

-- ============================================================================
group('Q：保留原生行为，不自动开 follow-mode')
-- ============================================================================

run('Q 加的 cursor 不跟随 motion，但编辑仍级联', function()
  reset([[{'x y z','x y z'}]], '{1, 0}')
  feed('Q')
  feed('j')
  feed('Q')
  feed('0')
  feed('w')
  assert_eq(marks(), '1:0,2:0', 'motion must not cascade without follow-mode')
  feed('rZ')
  assert_eq(lines(), 'Z y z|Z Z z')
end)

-- ============================================================================
group('<M-n>：下方同列加 cursor + follow-mode')
-- ============================================================================

run('<M-n> 列对齐且跟随 motion', function()
  reset([[{'hello world','hi there','hello world'}]], '{1, 6}')
  feed('<M-n>')
  assert_eq(marks(), '1:6')
  feed('<M-n>')
  assert_eq(marks(), '1:6,2:6', 'second cursor aligns to the same column')
  feed('w')
  assert_eq(marks(), '2:0,3:0', 'follow-mode: w cascades')
end)

-- ============================================================================
group('\\A：一次在所有匹配处添加 normal-mode cursor')
-- ============================================================================

run('\\A 选中全部匹配，重复按也能直接编辑', function()
  reset([[{'foo bar','x foo baz','foo qux','foo quux','foo corge'}]], '{3, 0}')
  feed('\\A')
  -- 5 处匹配 → 4 个额外 cursor（primary 在其中一个位置上）
  assert_eq(marks(), '1:0,2:2,4:0,5:0')
  assert_eq(mode(), 'n', 'stays in normal mode')
  local first = marks()
  feed('\\A')
  feed('\\A')
  assert_eq(marks(), first, 'repeat \\A must not add cursors')
  feed('ciwZZ')
  esc()
  assert_eq(lines(), 'ZZ bar|x ZZ baz|ZZ qux|ZZ quux|ZZ corge')
end)

run('\\A 唯一匹配时不加 cursor', function()
  reset([[{'solo here'}]], '{1, 0}')
  feed('\\A')
  assert_eq(marks(), '', 'no extra cursors for a unique word')
end)

run('\\A 支持 visual 选区（字面匹配）', function()
  -- 三行都以 "xy" 开头；从 visual 选 "xy" 后 \\A 应把其余两处也选上。
  reset([[{'xy foo xy','xy foo xy','xy bar xy'}]], '{1, 0}')
  feed('vll')
  feed('\\A')
  assert_eq(marks(), '2:0,3:0', 'the other two "xy" occurrences get cursors')
end)

-- ============================================================================
group('<C-l>：有 cursor 时清除（buffer-local，无 cursor 时不动）')
-- ============================================================================

--- 查询当前 n 模式 buffer-local <C-l> 是否存在。
local function cl_buflocal()
  return lua([[
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(0, 'n')) do
      if (m.lhs or ''):lower() == '<c-l>' then
        return true
      end
    end
    return false
  ]])
end

run('<C-l> 清除 cursor；无 cursor 时不挂映射', function()
  reset([[{'a b','a b'}]], '{1, 0}')
  assert_eq(cl_buflocal(), false, 'no buffer-local <C-l> before any session')

  feed('Q')
  feed('j')
  assert_eq(lua([[return require('vim._core.mcursor').active()]]), true)
  assert_eq(cl_buflocal(), true, 'mounted while a session exists')

  feed(vim.api.nvim_replace_termcodes('<C-l>', true, false, true))
  assert_eq(marks(), '', '<C-l> clears the cursors')
  assert_eq(lua([[return require('vim._core.mcursor').active()]]), false, 'session ends')
  assert_eq(cl_buflocal(), false, 'mapping unmounted after the session ends')
end)

run('<C-l> 清除 <C-n> 创建的 cursors', function()
  reset([[{'foo bar','foo bar','foo bar'}]], '{1, 0}')
  feed('<C-n>')
  feed('<C-n>')
  assert_eq(mode(), 'n', 'in normal mode')
  assert_eq(marks(), '1:0,2:0')
  feed(vim.api.nvim_replace_termcodes('<C-l>', true, false, true))
  assert_eq(marks(), '', '<C-l> clears cursors')
  assert_eq(cl_buflocal(), false, 'unmounted')
end)

run('无 cursor 时 <C-l> 保持原样（全局映射不受影响）', function()
  reset([[{'plain'}]], '{1, 0}')
  -- 模拟 keymaps.lua 的全局 <C-l> = <C-w>l
  lua([[vim.keymap.set('n', '<C-l>', '<C-w>l')]])
  assert_eq(cl_buflocal(), false)
  assert_eq(lua([[return vim.fn.maparg('<C-l>', 'n', false, true).rhs]]), '<C-w>l')
  -- 不该被我们改动
  feed(vim.api.nvim_replace_termcodes('<C-l>', true, false, true))
  assert_eq(lua([[return vim.fn.maparg('<C-l>', 'n', false, true).rhs]]), '<C-w>l')
  -- 清理全局映射（这是测试注入的）
  lua([[pcall(vim.keymap.del, 'n', '<C-l>')]])
end)

run('会话结束后还原被覆盖的原 buffer-local <C-l>', function()
  reset([[{'foo bar','foo bar'}]], '{1, 0}')
  -- 模拟 diff_preview 自己装的 buffer-local <C-l>
  lua([[vim.keymap.set('n', '<C-l>', function() end, { buffer = 0, nowait = true, silent = true, desc = 'diffpreview-move' })]])
  feed('<C-n>')
  assert_eq(cl_buflocal(), true, 'ours is mounted')
  feed(vim.api.nvim_replace_termcodes('<C-l>', true, false, true))
  assert_eq(marks(), '', 'cleared')
  -- 原来的应被还原
  local desc = lua([[
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(0, 'n')) do
      if (m.lhs or ''):lower() == '<c-l>' then
        return m.desc or ''
      end
    end
    return 'none'
  ]])
  assert_eq(desc, 'diffpreview-move', 'original buffer-local <C-l> restored')
  -- 清理：这条是测试自己注入的，不是配置里的，否则会污染后面的用例。
  lua([[pcall(vim.keymap.del, 'n', '<C-l>', { buffer = 0 })]])
  lua([[pcall(vim.keymap.del, 'x', '<C-l>', { buffer = 0 })]])
end)

run('Q / <M-n> 也能挂载与卸载 buffer-local <C-l>', function()
  reset([[{'aaa bbb','ccc ddd','eee fff'}]], '{1, 0}')
  feed('Q')
  assert_eq(cl_buflocal(), true, 'Q mounts')
  feed(vim.api.nvim_replace_termcodes('<C-l>', true, false, true))
  assert_eq(cl_buflocal(), false, 'Q unmounts')

  feed('<M-n>')
  assert_eq(cl_buflocal(), true, '<M-n> mounts')
  feed(vim.api.nvim_replace_termcodes('<C-l>', true, false, true))
  assert_eq(cl_buflocal(), false, '<M-n> unmounts')
end)

run('末行 <M-n> 无 cursor 时不挂载', function()
  reset([[{'aaa bbb','ccc ddd'}]], '{2, 0}')
  feed('<M-n>')
  assert_eq(marks(), '', 'no cursor created')
  assert_eq(cl_buflocal(), false, 'nothing to mount')
end)

-- ============================================================================
group('<C-p> / <C-x>：移除当前光标 / 跳过当前匹配')
-- ============================================================================

--- 查询会话键是否挂载（buffer-local）。
local function session_key_mounted(k)
  return lua(([[
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(0, 'n')) do
      if (m.lhs or ''):lower() == %q then return true end
    end
    return false
  ]]):format(k:lower()))
end

run('<C-p>/<C-x> 仅在会话期间挂载', function()
  reset([[{'foo bar','foo baz'}]], '{1, 0}')
  assert_eq(session_key_mounted('<C-p>'), false)
  assert_eq(session_key_mounted('<C-x>'), false)
  feed('Q')
  assert_eq(session_key_mounted('<C-p>'), true)
  assert_eq(session_key_mounted('<C-x>'), true)
  feed('<C-l>')
  assert_eq(session_key_mounted('<C-p>'), false)
  assert_eq(session_key_mounted('<C-x>'), false)
end)

run('<C-p> 删除当前 region（primary 换成另一个 cursor）', function()
  reset([[{'foo bar','foo baz','foo qux','foo quux'}]], '{1, 0}')
  feed('<C-n>')
  feed('<C-n>')
  feed('<C-n>')
  -- primary 在 foo4(4:0)，anchors=[1:0,2:0,3:0]
  assert_eq(marks(), '1:0,2:0,3:0')
  feed('<C-p>')
  -- 删掉最近的（靠近 primary 的）一个，primary 换成它
  assert_eq(#vim.split(marks(), ',', { plain = true }), 2, 'one region removed')
end)

run('<C-x> 跳过当前并前进到下一个匹配（anchor 不变）', function()
  reset([[{'foo bar','foo baz','foo qux','foo quux','foo corge'}]], '{1, 0}')
  feed('<C-n>') -- drops foo1, primary -> foo2
  assert_eq(marks(), '1:0')
  local c0 = cursor()
  feed('<C-x>')
  assert_eq(marks(), '1:0', 'anchor unchanged')
  assert_eq(cursor() ~= c0, true, 'primary advanced to the next match')
  feed('<C-x>')
  assert_eq(marks(), '1:0', 'anchor still unchanged')
end)

run('回归：@/ 是陈旧值时 <C-x> 仍能正确工作', function()
  -- 旧 bug：<C-n> 用 searchpos()，它**不写** @/；而 <C-x> 靠 @/ 找下一个。
  -- 于是 @/ 为空或陈旧时，<C-x> 直接报 "no more matches"。
  reset([[{'foo bar','foo baz','foo qux'}]], '{1, 0}')
  -- 先把 @/ 设成一个无关的旧值
  lua([[vim.fn.setreg('/', 'zzznotfound')]])
  feed('<C-n>')
  assert_eq(lua([[return vim.fn.getreg('/')]]), '\\<foo\\>', '<C-n> must record the pattern in @/')
  feed('<C-x>')
  -- 应前进到 foo3（不报 no more matches）
  assert_eq(marks(), '1:0', 'anchor unchanged')
  assert_eq(cursor(), '{ 3, 0 }', '<C-x> advanced using the recorded pattern')
end)

run('<C-x> 找不到更多匹配时不动并提示', function()
  reset([[{'foo bar','foo baz'}]], '{1, 0}')
  feed('<C-n>') -- primary -> foo2, anchor foo1
  local before = cursor()
  feed('<C-x>') -- no more after foo2
  assert_eq(cursor(), before, 'primary must not move')
  assert_eq(marks(), '1:0', 'anchors unchanged')
end)

run('会话结束后 <C-p>/<C-x> 还原成原映射', function()
  reset([[{'foo bar','foo baz'}]], '{1, 0}')
  lua([[vim.keymap.set('n', '<C-p>', function() end, { buffer = 0, desc = 'OLD-cp' })]])
  lua([[vim.keymap.set('n', '<C-x>', function() end, { buffer = 0, desc = 'OLD-cx' })]])
  feed('Q')
  feed('<C-l>')
  local got = lua([[
    local o = {}
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(0, 'n')) do
      if (m.lhs or ''):lower() == '<c-p>' or (m.lhs or ''):lower() == '<c-x>' then
        o[#o + 1] = (m.lhs or ''):lower() .. '=' .. tostring(m.desc)
      end
    end
    table.sort(o)
    return table.concat(o, ' ; ')
  ]])
  assert_eq(got, '<c-p>=OLD-cp ; <c-x>=OLD-cx', 'original mappings restored')
  lua([[pcall(vim.keymap.del, 'n', '<C-p>', { buffer = 0 })]])
  lua([[pcall(vim.keymap.del, 'n', '<C-x>', { buffer = 0 })]])
end)

-- ============================================================================
group('git 操作不接管：会话中 <leader>gu 保持原映射')
-- ============================================================================

--- 查询某条 buffer-local 映射的 desc（不存在则 nil）。
--- 注意：nvim_buf_get_keymap 返回的 lhs 已展开 leader（`,gu`），不是 `<leader>gu`。
local function gu_desc()
  return lua([[
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(0, 'n')) do
      if (m.lhs or ''):lower() == ',gu' then
        return m.desc or ''
      end
    end
    return 'NONE'
  ]])
end

run('有 cursor 时 <leader>gu 仍是原映射并正常执行', function()
  reset([[{'a b','a b'}]], '{1, 0}')
  -- 装一个和 gitsigns 同形的 buffer-local <leader>gu（本测试不依赖 git）
  lua([[vim.keymap.set('n', '<leader>gu', function() _G.__hit = true end, { buffer = 0, desc = 'fake-reset' })]])

  feed('Q')
  assert_eq(gu_desc(), 'fake-reset', 'gu mapping untouched while a session is active')
  lua([[_G.__hit = false]])
  feed(',gu')
  assert_eq(lua([[return _G.__hit]]), true, 'original reset callback runs')
  feed('<C-l>')
  lua([[pcall(vim.keymap.del, 'n', '<leader>gu', { buffer = 0 })]])
end)

-- ============================================================================

group('无匹配')
-- ============================================================================

run('没有下一个匹配时不加 cursor、不移动光标', function()
  reset([[{'alpha','beta'}]], '{1, 0}')
  feed('<C-n>')
  assert_eq(marks(), '')
  assert_eq(cursor(), '{ 1, 0 }')
end)

group('fs-edit 多光标')

local function open_files(names)
  lua([[vim.keymap.set({ 'n', 'x', 'o' }, 'H', '^')]])
  req('nvim_exec_lua', [[
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir)
    for _, name in ipairs(...) do
      vim.fn.writefile({}, dir .. '/' .. name)
    end
    require('lu5je0.ext.sidebar.sources.files.fs-edit').open_dir(dir, { inplace = true })
    vim.wo.wrap = false
    vim.api.nvim_win_set_cursor(0, { 1, vim.fn.getline(1):find('md') - 1 })
  ]], { names })
end

run('<leader>gu 跨多个改动块保留各文件的光标列和隐藏 ID', function()
  open_files({ 'A.md', 'B中文.md', 'gap.txt', 'README.md' })
  local original = lines()
  feed('<C-n>')
  feed('<C-n>')
  feed('ciwxy<Esc>')
  assert_eq(lines(), (original:gsub('%.md', '.xy')))
  local before = marks()
  local primary = cursor()
  feed(',gu')
  assert_eq(lines(), original)
  assert_eq(marks(), before)
  assert_eq(cursor(), primary)
  assert_eq(lua('return vim.bo.follow'), true)
  feed('rZ')
  assert_eq(lines(), (original:gsub('%.md', '.mZ')))
  feed('<C-l>')
end)

run('H 跳到各自的文件名开头，直接替换和 dH 均保留隐藏 ID', function()
  open_files({ '01.md', '02.md', '03.md' })
  local original = lines()
  feed('<C-n>')
  feed('<C-n>')
  feed('H')
  feed('rZ')
  assert_eq(lines(), (original:gsub(' 0', ' Z')))
  feed('$')
  feed('dH')
  assert_eq(lines(), (original:gsub(' 0%d%.md', ' d')))
  feed('<C-l>')
end)

run('多光标 yH 仅复制文件名内容，cH 保留每行 ID', function()
  open_files({ '01.md', '02.md' })
  local original = lines()
  feed('<C-n>')
  feed('yH')
  assert_eq(lua([[return vim.fn.getreg('"')]]), '02.')
  assert_eq(lines(), original)
  feed('$h')
  feed('cHZ<Esc>')
  assert_eq(lines(), (original:gsub('0%d%.md', 'Zmd')))
  feed('<C-l>')
end)

run('操作符统一裁剪任意 motion，保留寄存器、多光标和撤销', function()
  open_files({ '01.md', '02.md', '03.md' })
  lua([[
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(0, 'o')) do
      assert(m.lhs == 'd' or m.lhs == 'c' or m.lhs == 'y', m.lhs)
    end
    vim.keymap.set('o', 'Q', '0', { buffer = true })
    local line = vim.fn.getline(2)
    vim.api.nvim_buf_set_lines(0, 1, 2, false, { '  ' .. line })
  ]])
  local original = lines()
  feed('<C-n>')
  feed('<C-n>')
  feed('"ayF/')
  assert_eq(lua([[return vim.fn.getreg('a')]]), '03.')
  assert_eq(lines(), original)
  for _, motion in ipairs({ 'F/', '1|', '8h', 'Q', 'H', '0', '<Home>', '2B' }) do
    feed('$h')
    feed('d' .. motion)
    assert_eq(lines(), (original:gsub('0%d%.md', 'md')), motion)
    feed('u')
    assert_eq(lines(), original, motion)
  end
  feed('$h')
  feed('cF/')
  assert_eq(mode(), 'i')
  feed('XY<Esc>')
  assert_eq(lines(), (original:gsub('0%d%.md', 'XYmd')))
  feed('u')
  assert_eq(lines(), original)
  feed('<C-l>')
end)

run('文件名开头的空范围 change 和空文件名 cc 都在 ID 后插入', function()
  open_files({ '01.md', '02.md' })
  local original = lines()
  feed('<C-n>')
  feed('0')
  feed('c0pre<Esc>')
  assert_eq(lines(), (original:gsub(' 0', ' pre0')))
  feed('0')
  feed('d$')
  assert_eq(lines(), (original:gsub('0%d%.md', '')))
  feed('ccnew<Esc>')
  assert_eq(lines(), (original:gsub('0%d%.md', 'new')))
  feed('<C-l>')
end)

run('整行操作保留 ID，按字符操作不合并文件行', function()
  open_files({ '01.md', '02.md', '03.md' })
  local original = lines()
  local rows = vim.split(original, '|', { plain = true })
  feed('d2w')
  assert_eq(lines(), original)
  feed('yy')
  assert_eq(lua([[return vim.fn.getreg('"')]]), rows[1] .. '\n')
  feed('d2d')
  assert_eq(lines(), rows[3])
  feed('u')
  assert_eq(lines(), original)
  feed('dd')
  assert_eq(lines(), rows[2] .. '|' .. rows[3])
  feed('u')
  assert_eq(lines(), original)
end)

run('取消操作保留重复目标，离开 fs-edit 恢复原 operatorfunc', function()
  open_files({ '01.md', '02.md' })
  lua([[
    _G.saved_op = vim.go.operatorfunc
    _G.test_op = function() end
    vim.go.operatorfunc = _G.test_op
  ]])
  feed('d<Esc>')
  assert_eq(lua('return vim.go.operatorfunc == _G.test_op'), true)
  local original = lines()
  feed('cF/abc<Esc>')
  feed('j$h')
  feed('d<Esc>')
  feed('.')
  assert_eq(mode(), 'n')
  assert_eq(lines(), (original:gsub('0%d%.md', 'abcmd')))
  lua('vim.cmd.enew()')
  assert_eq(lua('return vim.go.operatorfunc == _G.test_op'), true)
  lua('vim.go.operatorfunc = _G.saved_op; _G.test_op, _G.saved_op = nil, nil')
end)

run('Visual 选区预览和重放都跳过 ID，包括未映射的动作', function()
  open_files({ '01.md', '02.md', '03.md' })
  local original = lines()
  feed('<C-n>')
  feed('<C-n>')
  for _, motion in ipairs({ 'H', '0', '5h', 'F/', '1|' }) do
    feed('v' .. motion)
    assert_eq(cursor(), '{ 3, 8 }', motion)
    assert_eq(lua([[
      local ns = vim.api.nvim_create_namespace('nvim.multicursor.cursor')
      return vim.inspect(vim.tbl_map(function(m) return m[3] end, vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {})))
    ]]), '{ 8, 8 }', motion)
    feed('rZ')
    assert_eq(lines(), (original:gsub('0%d%.m', 'ZZZZ')), motion)
    feed('u')
    assert_eq(lines(), original, motion)
    feed('$h')
  end
  feed('<C-l>')
end)

run('0、h、b 和跨行移动都把每个光标限制在各自的文件名内', function()
  open_files({ '01.md', '02.md', '03.md' })
  lua([[
    local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
    lines[2] = '  ' .. lines[2]
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    vim.api.nvim_win_set_cursor(0, { 1, lines[1]:find('md') - 1 })
  ]])
  local original = lines()
  feed('<C-n>')
  feed('<C-n>')
  for _, keys in ipairs({ '0', 'h', 'l2h', 'b', '1|', 'F/', '^', '<Left>' }) do
    feed(keys)
    assert_eq(marks(), '1:8,2:10', keys)
    assert_eq(cursor(), '{ 3, 8 }', keys)
  end
  feed('0hrZ')
  assert_eq(lines(), (original:gsub(' 0', ' Z')))
  feed('<C-l>')
  feed('k')
  assert_eq(cursor(), '{ 2, 10 }')
end)

run('文件名边界保护操作符、选区和插入，不影响 cc', function()
  open_files({ '01.md', '02.md' })
  local original = lines()
  feed('<C-n>')
  feed('d0')
  assert_eq(lines(), (original:gsub('0%d%.md', 'md')))
  feed('dh')
  assert_eq(lines(), (original:gsub('0%d%.md', 'md')))
  feed('vhrZ')
  assert_eq(lines(), (original:gsub('0%d%.md', 'Zd')))
  feed('i<Left><BS>X<Esc>')
  assert_eq(lines(), (original:gsub('0%d%.md', 'XZd')))
  feed('ccnew<Esc>')
  assert_eq(lines(), (original:gsub('0%d%.md', 'new')))
  feed('<C-l>')
end)

run('连续输入和不同长度的文件名共用安全的退格范围', function()
  open_files({ 'A.md', 'LONGNAME.md' })
  local original = lines()
  feed('<C-n>')
  feed('2h')
  feed('i<BS><Esc>')
  assert_eq(lines(), original)
  feed('0iX<BS>Y<Esc>')
  assert_eq(lines(), (original:gsub(' ', ' Y')))
  feed('Inew<Esc>')
  assert_eq(lines(), (original:gsub(' ', ' newY')))
  feed('0brZ')
  assert_eq(lines(), (original:gsub(' ', ' ZewY')))
  feed('<C-l>')
end)

run('Kitty 副光标跟随屏幕上的文件名', function()
  open_files({ 'AGENTS.md', 'README.md' })
  lua([[
    _G.tty_seq = ''
    vim.api.nvim_ui_send = function(seq) _G.tty_seq = seq end
    require('vim._core.mcursor').tty_cursors(true)
  ]])
  feed('<C-n>')
  local function check_cell()
    assert_eq(lua([[
      vim.cmd('redraw!')
      local row, col = _G.tty_seq:match('%[>29;2:(%d+):(%d+)')
      if not row then return _G.tty_seq end
      return vim.fn.screenstring(tonumber(row), tonumber(col))
    ]]), 'm', 'Kitty cursor must land on the m in AGENTS.md')
  end
  check_cell()
  lua('vim.wo.conceallevel = 0')
  check_cell()
  lua('vim.wo.conceallevel = 3')
  check_cell()
  feed('ciwtxt<Esc>')
  assert_eq(lines():gsub('/%d+ ', ''), 'AGENTS.txt|README.txt')
  feed('<C-l>')
end)

-- ============================================================================

-- 直接停掉子进程（不要用 :qa!：--embed 会先关掉 channel，导致 rpcrequest 报 E5113）。
vim.fn.jobstop(chan)

print(('\n%d passed, %d failed'):format(passed, failed))
if failed > 0 then
  os.exit(1)
end
