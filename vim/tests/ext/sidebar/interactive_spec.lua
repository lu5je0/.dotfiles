-- Sidebar interactive tests.
-- Spins up real buffer + window, real fixture directories, real cwd switches.
-- vim.system is mocked because git is async and we already cover its parser
-- in spec.lua; this file targets state-machine behaviour only.
--
-- Usage: cd vim && nvim --headless -u NONE -l tests/ext/sidebar/interactive_spec.lua

local repo_root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h:h:h')
vim.opt.runtimepath:prepend(repo_root .. '/vim')

local files = require('lu5je0.ext.sidebar.sources.files')
local sidebar = require('lu5je0.ext.sidebar.init')
local state = require('lu5je0.ext.sidebar.state')
local config = require('lu5je0.ext.sidebar.config')
local tabs = require('lu5je0.ext.sidebar.tabs')
local navigation = require('lu5je0.ext.sidebar.actions.navigation')

for _, hl in ipairs(config.highlights) do
  vim.api.nvim_set_hl(0, hl[1], hl[2])
end

local _aug = vim.api.nvim_create_augroup('SidebarTest', { clear = true })
vim.api.nvim_create_autocmd('DirChanged', {
  group = _aug,
  callback = sidebar._on_dir_changed,
})

local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h') .. '/helpers.lua')
local color = h.color
local dump = h.dump
local passed, failed = 0, 0

local function assert_eq(actual, expected, msg)
  if actual ~= expected then
    error(string.format('%s\n      actual:   %s\n      expected: %s',
      msg or 'mismatch', dump(actual), dump(expected)), 2)
  end
end

local function assert_truthy(v, msg)
  if not v then error(msg or 'expected truthy, got nil/false', 2) end
end

-- ============================================================================
-- fixture helpers
-- ============================================================================

local function realpath(p)
  return vim.fn.resolve(vim.fn.fnamemodify(p, ':p')):gsub('/+$', '')
end

local function mkdir(path)
  assert(vim.fn.mkdir(path, 'p') == 1, 'mkdir failed: ' .. path)
end

local function touch(path)
  local fd = assert(io.open(path, 'w'))
  fd:close()
end

-- Build: <root>/{alpha/{a.txt}, beta/{b.txt}, top.txt}
local function make_fixture()
  local root = realpath(vim.fn.tempname() .. '-tsbar')
  mkdir(root .. '/alpha')
  mkdir(root .. '/beta')
  touch(root .. '/alpha/a.txt')
  touch(root .. '/beta/b.txt')
  touch(root .. '/top.txt')
  return root
end

local function rmrf(path)
  if path and path ~= '' and path:match('/tmp/') then
    vim.fn.delete(path, 'rf')
  end
end

-- ============================================================================
-- environment setup/teardown
-- ============================================================================

local _orig_vim_system = vim.system
local _system_calls = {}
local _system_stdout = ''

local function install_system_mock()
  _system_calls = {}
  vim.system = function(cmd, opts, cb)
    _system_calls[#_system_calls + 1] = cmd
    if cb then
      vim.schedule(function()
        cb({ code = 0, stdout = _system_stdout, stderr = '' })
      end)
    end
    return { wait = function() return { code = 0, stdout = _system_stdout, stderr = '' } end }
  end
end

local function restore_system()
  vim.system = _orig_vim_system
end

local function reset_state()
  -- per-tab state via metatable; clear current tab's entries
  state.files.root = nil
  state.files._root_cache = {}
  state.files._cursor_cache = {}
  state.files.git_status_map = {}
  state.files.display_items = {}
  state.files.selected_nodes = {}
  state.files._clipboard = nil
  state.files.hide_dotfiles = true
  state.active_tab_idx = tabs.index_of('files')
  -- global
  state._is_jumping = false
  state._last_pushed_cwd = nil
  state.pwd_stack = require('lu5je0.lang.stack'):create()
  state.pwd_forward_stack = require('lu5je0.lang.stack'):create()
end

local function open_fake_sidebar()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = 'nofile'
  local win = vim.api.nvim_open_win(buf, false, {
    relative = 'editor', row = 0, col = 0, width = 30, height = 20,
    style = 'minimal', focusable = false,
  })
  state.buf = buf
  state.win = win
  return buf, win
end

local function close_fake_sidebar()
  files.stop_watchers()
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    vim.api.nvim_win_close(state.win, true)
  end
  if state.buf and vim.api.nvim_buf_is_valid(state.buf) then
    vim.api.nvim_buf_delete(state.buf, { force = true })
  end
  state.win = nil
  state.buf = nil
end

local _initial_cwd = vim.fn.getcwd()

local function with_fixture(fn)
  local fixture = make_fixture()
  reset_state()
  install_system_mock()
  vim.cmd('cd ' .. vim.fn.fnameescape(fixture))
  open_fake_sidebar()

  local confirm, executable, notify, input = vim.fn.confirm, vim.fn.executable, vim.notify, vim.ui.input
  local ok, err = pcall(fn, fixture)
  vim.fn.confirm, vim.fn.executable, vim.notify, vim.ui.input = confirm, executable, notify, input

  close_fake_sidebar()
  vim.cmd('cd ' .. vim.fn.fnameescape(_initial_cwd))
  restore_system()
  rmrf(fixture)
  if not ok then error(err, 0) end
end

local function run(name, fn)
  io.write('  ' .. name .. ' ... ')
  local ok, err = pcall(with_fixture, fn)
  if ok then
    io.write(color.green .. 'PASS' .. color.reset .. '\n')
    passed = passed + 1
  else
    io.write(color.red .. 'FAIL' .. color.reset .. '\n    ' .. tostring(err) .. '\n')
    failed = failed + 1
  end
end

-- ============================================================================
-- group: cd_to_node / cd_parent / cd_home
-- ============================================================================

io.write(color.cyan .. 'cd actions' .. color.reset .. '\n')

run('cd_to_node enters dir, stashes old root in cache, resets cursor', function(fixture)
  files.render() -- builds root for fixture
  local original_root = state.files.root
  assert_eq(state.files.root.abs_path, fixture)

  -- find display item for "alpha" and put cursor on it
  local target_line
  for i, item in ipairs(state.files.display_items) do
    if item.type == 'dir' and item.node.name == 'alpha' then
      target_line = i
      break
    end
  end
  assert_truthy(target_line, 'alpha not found in display_items')
  vim.api.nvim_win_set_cursor(state.win, { target_line, 0 })

  files.cd_to_node()

  assert_eq(realpath(vim.fn.getcwd()), fixture .. '/alpha')
  -- DirChanged autocmd ran: root replaced
  assert_truthy(state.files.root, 'expected root to exist after DirChanged')
  assert_eq(state.files.root.abs_path, fixture .. '/alpha')
  -- old root cached under old cwd
  assert_eq(state.files._root_cache[fixture], original_root)
  -- cursor reset to top
  local cur = vim.api.nvim_win_get_cursor(state.win)
  assert_eq(cur[1], 1)
end)

run('cd_parent stashes current root, navigates up', function(fixture)
  vim.cmd('cd ' .. vim.fn.fnameescape(fixture .. '/alpha'))
  reset_state() -- clear pwd_stack/_root_cache after the explicit cd
  files.render()
  local sub_root = state.files.root
  assert_eq(sub_root.abs_path, fixture .. '/alpha')

  files.cd_parent()

  assert_eq(realpath(vim.fn.getcwd()), fixture)
  assert_eq(state.files._root_cache[fixture .. '/alpha'], sub_root)
  assert_eq(state.files.root.abs_path, fixture)
end)

run('cd_to_node restores cached root when re-entering a known dir', function(fixture)
  files.render()
  -- enter alpha
  for i, item in ipairs(state.files.display_items) do
    if item.type == 'dir' and item.node.name == 'alpha' then
      vim.api.nvim_win_set_cursor(state.win, { i, 0 })
      break
    end
  end
  files.cd_to_node()
  local alpha_root = state.files.root
  -- cd back up
  files.cd_parent()
  -- enter alpha again — should be the same cached root object
  for i, item in ipairs(state.files.display_items) do
    if item.type == 'dir' and item.node.name == 'alpha' then
      vim.api.nvim_win_set_cursor(state.win, { i, 0 })
      break
    end
  end
  files.cd_to_node()
  assert_eq(state.files.root, alpha_root)
end)

-- ============================================================================
-- group: DirChanged autocmd handler
-- ============================================================================

io.write(color.cyan .. 'DirChanged handler' .. color.reset .. '\n')

run('external :cd swaps root and clears stale git_status_map', function(fixture)
  files.render()
  state.files.git_status_map = { ['stale.txt'] = { hl = 'X', glyph = 'x', xy = '??' } }
  local original_root = state.files.root

  vim.cmd('cd ' .. vim.fn.fnameescape(fixture .. '/beta'))
  -- DirChanged autocmd fires synchronously via :cd; verify outcome
  assert_eq(realpath(vim.fn.getcwd()), fixture .. '/beta')
  assert_eq(state.files._root_cache[fixture], original_root)
  assert_eq(state.files.root.abs_path, fixture .. '/beta')
  -- stale entry must be gone
  assert_eq(state.files.git_status_map['stale.txt'], nil)
end)

run('window-scope DirChanged is ignored (root unchanged)', function(fixture)
  files.render()
  local original_root = state.files.root
  -- Simulate by calling _on_dir_changed directly with scope=window, since
  -- triggering :lcd from a fake floating window would also fire scope=window
  -- but with a real cwd flip we'd lose the assertion target.
  sidebar._on_dir_changed({ match = 'window' })
  assert_eq(state.files.root, original_root)
end)

run('autocmd no-op when new_cwd matches current root abs_path', function(fixture)
  files.render()
  local original_root = state.files.root
  -- Manually invoke handler with a tabpage-scope event but cwd unchanged
  sidebar._on_dir_changed({ match = 'global' })
  assert_eq(state.files.root, original_root)
  -- No spurious cache writes for the same cwd
  assert_eq(state.files._root_cache[fixture], nil)
end)

-- ============================================================================
-- group: back / forward
-- ============================================================================

io.write(color.cyan .. 'back / forward' .. color.reset .. '\n')

run('back pops to previous cwd, forward re-enters', function(fixture)
  files.render()
  -- step into alpha via :cd (DirChanged pushes onto pwd_stack)
  state.pwd_stack:push(fixture) -- seed pwd_stack with current cwd
  state._last_pushed_cwd = fixture
  vim.cmd('cd ' .. vim.fn.fnameescape(fixture .. '/alpha'))
  assert_truthy(state.pwd_stack:count() >= 2, 'expected stack to grow after :cd')

  navigation.back()
  assert_eq(realpath(vim.fn.getcwd()), fixture)
  assert_truthy(state.pwd_forward_stack:count() >= 1, 'expected forward stack to grow on back')

  navigation.forward()
  assert_eq(realpath(vim.fn.getcwd()), fixture .. '/alpha')
  assert_eq(state.pwd_forward_stack:count(), 0)
end)

run('back is a no-op when stack has only the initial cwd', function(fixture)
  files.render()
  state.pwd_stack:push(fixture)
  state._last_pushed_cwd = fixture
  navigation.back()
  assert_eq(realpath(vim.fn.getcwd()), fixture)
end)

-- ============================================================================
-- group: reveal a directory target
-- ============================================================================

io.write(color.cyan .. 'reveal directory' .. color.reset .. '\n')

run('directory aliases reveal the file inside cwd without following a symlink leaf', function(fixture)
  local alias = vim.fn.tempname()
  assert(vim.uv.fs_symlink(fixture, alias, { dir = true }))
  assert(vim.uv.fs_symlink(fixture .. '/top.txt', fixture .. '/alpha/link.txt'))
  local target = { path = alias .. '/alpha/link.txt' }
  assert_truthy(files.prepare_locate(target))
  assert_eq(target.path, fixture .. '/alpha/link.txt')
  files.find_file(alias .. '/alpha/link.txt')
  assert_eq(vim.fn.getcwd(), fixture)
  local row = vim.api.nvim_win_get_cursor(state.win)[1]
  assert_eq(state.files.display_items[row].node.abs_path, target.path)
  assert(vim.uv.fs_unlink(alias))
end)

run('find_file on cwd itself keeps cwd and lands on the root row', function(fixture)
  files.find_file(fixture)

  assert_eq(realpath(vim.fn.getcwd()), fixture)
  local item = state.files.display_items[1]
  assert_truthy(item, 'expected a root row in display_items')
  assert_eq(item.type, 'root')
end)

run('find_file on a subdirectory reveals it without changing cwd', function(fixture)
  files.find_file(fixture .. '/alpha')

  assert_eq(realpath(vim.fn.getcwd()), fixture)
  local found
  for _, item in ipairs(state.files.display_items) do
    if item.type == 'dir' and item.node and realpath(item.node.abs_path) == fixture .. '/alpha' then
      found = item
      break
    end
  end
  assert_truthy(found, 'expected alpha to be revealed in display_items')
end)

-- ============================================================================
-- group: file selection and operations
-- ============================================================================

io.write(color.cyan .. 'file selection and operations' .. color.reset .. '\n')

local function setup_file_keys()
  files.render()
  vim.api.nvim_set_current_win(state.win)
  require('lu5je0.ext.sidebar.keymaps').apply_for_tab(state.active_tab_idx)
end

local function setup_delete(use_trash)
  setup_file_keys()
  local executable = vim.fn.executable
  vim.fn.executable = function(cmd)
    if cmd == 'q-trash' then return use_trash and 1 or 0 end
    return executable(cmd)
  end
  local prompts = {}
  vim.fn.confirm = function(prompt, _, default)
    prompts[#prompts + 1] = prompt
    assert_eq(default, 2)
    return 1
  end
  return prompts
end

local function keys(input)
  vim.api.nvim_feedkeys(vim.keycode(input), 'mx', false)
end

run('yy copies marked rows in tree order and p pastes into the unmarked directory', function(fixture)
  setup_file_keys()
  keys('Gmm2Gmmjyy')
  local cb = state.files._clipboard
  assert_eq(cb.action, 'copy')
  assert_truthy(h.eq(cb.paths, { fixture .. '/alpha', fixture .. '/top.txt' }), dump(cb.paths))
  assert_eq(next(state.files.selected_nodes), nil)
  keys('p')
  assert_eq(state.files._clipboard, nil)
  for _, path in ipairs({ 'alpha/a.txt', 'top.txt', 'beta/alpha/a.txt', 'beta/top.txt', 'beta/b.txt' }) do
    assert_eq(vim.fn.filereadable(fixture .. '/' .. path), 1, path)
  end
end)

run('dd combines Visual ranges, skips descendants and only moves on paste', function(fixture)
  touch(fixture .. '/two.txt')
  setup_file_keys()
  files.find_file(fixture .. '/alpha')
  -- alpha, a.txt | beta | top.txt, two.txt
  keys('VjmmGVkmmkdd')
  local cb = state.files._clipboard
  assert_eq(cb.action, 'move')
  assert_truthy(h.eq(cb.paths, { fixture .. '/alpha', fixture .. '/top.txt', fixture .. '/two.txt' }), dump(cb.paths))
  assert_eq(next(state.files.selected_nodes), nil)
  assert_eq(vim.fn.filereadable(fixture .. '/alpha/a.txt'), 1)
  keys('p')
  for _, path in ipairs({ 'alpha/a.txt', 'top.txt', 'two.txt' }) do
    assert_eq(vim.fn.filereadable(fixture .. '/' .. path), 0, path)
    assert_eq(vim.fn.filereadable(fixture .. '/beta/' .. path), 1, path)
  end
  assert_eq(vim.fn.filereadable(fixture .. '/beta/a.txt'), 0)
end)

local function expect_warning()
  local messages = {}
  vim.notify = function(msg, level)
    if level == vim.log.levels.WARN or level == vim.log.levels.ERROR then messages[#messages + 1] = msg end
  end
  return function(text)
    local msg = table.remove(messages, 1)
    assert_truthy(msg and msg:find(text, 1, true), 'expected ' .. text .. ', got ' .. tostring(msg))
  end
end

run('dd on parent and child rejects paste on the child, then retries once elsewhere', function(fixture)
  setup_file_keys()
  local warning = expect_warning()
  files.find_file(fixture .. '/alpha')
  keys('Vjmmddp')
  warning('itself')
  assert_truthy(h.eq(state.files._clipboard.paths, { fixture .. '/alpha' }))
  assert_eq(vim.fn.filereadable(fixture .. '/alpha/a.txt'), 1)
  keys('jp')
  assert_eq(state.files._clipboard, nil)
  assert_eq(vim.fn.filereadable(fixture .. '/beta/alpha/a.txt'), 1)
end)

run('copy rejects the entire batch for a descendant reached through a symlink', function(fixture)
  mkdir(fixture .. '/beta/sub')
  assert(vim.uv.fs_symlink(fixture .. '/beta/sub', fixture .. '/link', { dir = true }))
  setup_file_keys()
  local warning = expect_warning()
  keys('2GVjyjp')
  warning('subdirectory')
  assert_eq(#state.files._clipboard.paths, 2)
  assert_eq(vim.fn.isdirectory(fixture .. '/beta/sub/alpha'), 0)
  assert_eq(vim.fn.isdirectory(fixture .. '/beta/sub/beta'), 0)
end)

run('moving several items back to the source directory does not implicitly rename them', function(fixture)
  setup_file_keys()
  local warning = expect_warning()
  keys('2GVjdggp')
  warning('Already in the destination')
  assert_eq(#state.files._clipboard.paths, 2)
  assert_eq(vim.fn.isdirectory(fixture .. '/alpha'), 1)
  assert_eq(vim.fn.isdirectory(fixture .. '/alpha-copy'), 0)
end)

run('a missing or replaced source cancels all writes before moving the first item', function(fixture)
  setup_file_keys()
  local warning = expect_warning()
  keys('2GmmGmmkdd')
  assert(vim.uv.fs_rename(fixture .. '/top.txt', fixture .. '/saved.txt'))
  keys('p')
  warning('ENOENT')
  touch(fixture .. '/top.txt')
  keys('p')
  warning('replaced')
  assert_eq(#state.files._clipboard.paths, 2)
  assert_eq(vim.fn.isdirectory(fixture .. '/beta/alpha'), 0)
  assert_eq(vim.fn.filereadable(fixture .. '/top.txt'), 1)
end)

run('a destination that disappears or becomes a file leaves the clipboard intact', function(fixture)
  setup_file_keys()
  local warning = expect_warning()
  keys('Gyyk')
  assert(vim.uv.fs_rename(fixture .. '/beta', fixture .. '/saved'))
  keys('p')
  warning('ENOENT')
  touch(fixture .. '/beta')
  keys('p')
  warning('Not a directory')
  assert_eq(state.files._clipboard.paths[1], fixture .. '/top.txt')
end)

run('conflict prompts protect dangling links and recheck renamed paths and clipboard ownership', function(fixture)
  local link = fixture .. '/beta/alpha'
  assert(vim.uv.fs_symlink('missing', link))
  setup_file_keys()
  local warning = expect_warning()
  local answer
  vim.ui.input = function(_, cb) answer = cb end
  keys('2Gddjp')
  answer(link)
  warning('already exists')
  keys('p')
  answer(fixture .. '/alpha/nested')
  warning('itself')
  keys('p')
  answer(nil)
  assert_eq(state.files._clipboard.paths[1], fixture .. '/alpha')
  keys('pGyy')
  answer(fixture .. '/beta/stale')
  warning('clipboard changed')
  assert_eq(vim.uv.fs_readlink(link), 'missing')
  assert_eq(vim.fn.isdirectory(fixture .. '/beta/stale'), 0)
  assert_eq(state.files._clipboard.paths[1], fixture .. '/top.txt')
end)

run('same-name sources reserve distinct targets without replacing existing files or dangling links', function(fixture)
  mkdir(fixture .. '/dest')
  assert(vim.fn.writefile({ 'A' }, fixture .. '/alpha/x.txt') == 0)
  assert(vim.fn.writefile({ 'B' }, fixture .. '/beta/x.txt') == 0)
  touch(fixture .. '/dest/x.txt')
  assert(vim.uv.fs_symlink('missing', fixture .. '/dest/x-copy.txt'))
  setup_file_keys()
  files.find_file(fixture .. '/alpha/x.txt')
  keys('mm')
  files.find_file(fixture .. '/beta/x.txt')
  keys('mmyyjp')
  assert_eq(vim.fn.readfile(fixture .. '/dest/x-copy-2.txt')[1], 'A')
  assert_eq(vim.fn.readfile(fixture .. '/dest/x-copy-3.txt')[1], 'B')
  assert_eq(vim.uv.fs_readlink(fixture .. '/dest/x-copy.txt'), 'missing')
  assert_eq(vim.fn.getfsize(fixture .. '/dest/x.txt'), 0)
end)

run('a late conflict stops the batch and retry skips completed moves', function(fixture)
  touch(fixture .. '/two.txt')
  setup_file_keys()
  local warning = expect_warning()
  keys('2Gmm4GVjmm3Gdd')
  local publish = require('lu5je0.ext.sidebar.sources.files.fs-edit.publish')
  local move = publish.move
  publish.move = function(src, dst)
    if dst == fixture .. '/beta/top.txt' then vim.fn.writefile({ 'external' }, dst) end
    return move(src, dst)
  end
  local ok, err = pcall(keys, 'p')
  publish.move = move
  assert(ok, err)
  warning('1/3')
  assert_eq(vim.fn.readfile(fixture .. '/beta/top.txt')[1], 'external')
  assert_eq(vim.fn.isdirectory(fixture .. '/beta/alpha'), 1)
  assert_truthy(h.eq(state.files._clipboard.paths, { fixture .. '/top.txt', fixture .. '/two.txt' }))
  assert_eq(vim.fn.filereadable(fixture .. '/beta/two.txt'), 0)
  keys('2Gp')
  assert_eq(state.files._clipboard, nil)
  assert_eq(vim.fn.filereadable(fixture .. '/beta/top-copy.txt'), 1)
  assert_eq(vim.fn.filereadable(fixture .. '/beta/two.txt'), 1)
end)

run('a failed cp leaves no partial destination and keeps the source for retry', function(fixture)
  setup_file_keys()
  local warning = expect_warning()
  keys('2Gyyj')
  local system = vim.fn.system
  vim.fn.system = function(cmd)
    if cmd[1] == 'cp' then
      touch(cmd[#cmd])
      return system({ 'sh', '-c', 'echo "copy failure" >&2; exit 1' })
    end
    return system(cmd)
  end
  local ok, err = pcall(keys, 'p')
  vim.fn.system = system
  assert(ok, err)
  warning('copy failure')
  assert_eq(state.files._clipboard.paths[1], fixture .. '/alpha')
  assert_truthy(h.eq(vim.fn.readdir(fixture .. '/beta'), { 'b.txt' }))
  keys('3Gp')
  assert_eq(state.files._clipboard, nil)
  assert_eq(vim.fn.filereadable(fixture .. '/beta/alpha/a.txt'), 1)
end)

run('ma never truncates an existing file and mk warns about an existing directory', function(fixture)
  setup_file_keys()
  local warning = expect_warning()
  vim.fn.writefile({ 'keep me' }, fixture .. '/top.txt')
  vim.ui.input = function(_, cb) cb(fixture .. '/top.txt') end
  keys('Gma')
  warning('EEXIST')
  assert_eq(vim.fn.readfile(fixture .. '/top.txt')[1], 'keep me')
  vim.ui.input = function(_, cb) cb(fixture .. '/alpha') end
  keys('mk')
  warning('Already exists')
  vim.ui.input = function(_, cb) cb(fixture .. '/new/file.txt') end
  keys('ma')
  assert_eq(vim.fn.filereadable(fixture .. '/new/file.txt'), 1)
end)

run('mv rejects recursive names, occupied links and failed moves without renaming the buffer', function(fixture)
  assert(vim.uv.fs_symlink('missing', fixture .. '/link'))
  setup_file_keys()
  local warning = expect_warning()
  vim.ui.input = function(_, cb) cb('alpha/sub/dir') end
  keys('2Gmv')
  warning('itself')
  assert_eq(vim.fn.isdirectory(fixture .. '/alpha/sub'), 0)
  local buf = vim.fn.bufadd(fixture .. '/top.txt')
  vim.ui.input = function(_, cb) cb('link') end
  keys('Gmv')
  warning('Already exists')
  assert_eq(vim.uv.fs_readlink(fixture .. '/link'), 'missing')
  local publish = require('lu5je0.ext.sidebar.sources.files.fs-edit.publish')
  local move = publish.move
  publish.move = function() return false, 'denied' end
  vim.ui.input = function(_, cb) cb('renamed.txt') end
  local ok, err = pcall(keys, 'mv')
  publish.move = move
  assert(ok, err)
  warning('denied')
  assert_eq(vim.api.nvim_buf_get_name(buf), fixture .. '/top.txt')
  assert_eq(vim.fn.filereadable(fixture .. '/top.txt'), 1)
  keys('mv')
  assert_eq(vim.api.nvim_buf_get_name(buf), fixture .. '/renamed.txt')
  vim.api.nvim_buf_delete(buf, { force = true })
end)

run('Visual mm fills a partially marked range and clears only that range on repeat', function(fixture)
  setup_file_keys()
  keys('Gmm2GmmVjmm')
  assert_eq(vim.tbl_count(state.files.selected_nodes), 3)
  keys('Vkmm')
  assert_eq(vim.tbl_count(state.files.selected_nodes), 1)
  keys('yy')
  assert_truthy(h.eq(state.files._clipboard.paths, { fixture .. '/top.txt' }))
end)

run('single and Visual clipboard actions skip the root and respect the explicit range', function(fixture)
  setup_file_keys()
  keys('ggyydd')
  assert_eq(state.files._clipboard, nil)
  keys('jyy')
  assert_truthy(h.eq(state.files._clipboard.paths, { fixture .. '/alpha' }))
  keys('jdd')
  assert_truthy(h.eq(state.files._clipboard.paths, { fixture .. '/beta' }))
  keys('GmmggV2jy')
  assert_truthy(h.eq(state.files._clipboard.paths, { fixture .. '/alpha', fixture .. '/beta' }))
  keys('Vkd')
  assert_eq(state.files._clipboard.action, 'move')
  assert_truthy(h.eq(state.files._clipboard.paths, { fixture .. '/alpha', fixture .. '/beta' }))
  assert_eq(vim.tbl_count(state.files.selected_nodes), 1)
end)

run('Visual D skips the root and deletes an expanded directory only once', function(fixture)
  local prompts = setup_delete(false)
  files.find_file(fixture .. '/alpha')
  keys('4GVggD')
  assert_eq(vim.fn.mode(), 'n')
  assert_eq(#prompts, 1)
  assert_truthy(prompts[1]:find('2 items', 1, true) and prompts[1]:find('permanent', 1, true))
  assert_eq(vim.fn.isdirectory(fixture .. '/alpha'), 0)
  assert_eq(vim.fn.isdirectory(fixture .. '/beta'), 0)
  assert_eq(vim.fn.filereadable(fixture .. '/top.txt'), 1)
  assert_eq(state.files.display_items[vim.fn.line('.')].node.name, 'top.txt')
end)

run('mm selects nonadjacent rows across renders, D leaves the unmarked cursor row alone', function(fixture)
  local prompts = setup_delete(false)
  keys('ggDmmjmmGmmk')
  assert_eq(#prompts, 0)
  assert_eq(vim.tbl_count(state.files.selected_nodes), 2)
  files.render()
  keys('D')
  assert_eq(#prompts, 1)
  assert_eq(vim.fn.isdirectory(fixture .. '/alpha'), 0)
  assert_eq(vim.fn.filereadable(fixture .. '/top.txt'), 0)
  assert_eq(vim.fn.filereadable(fixture .. '/beta/b.txt'), 1)
  assert_eq(state.files.display_items[vim.fn.line('.')].node.name, 'beta')
  assert_eq(next(state.files.selected_nodes), nil)
end)

run('cancel preserves marks, U clears them and normal D deletes only the current file', function(fixture)
  local prompts = setup_delete(false)
  local confirm = vim.fn.confirm
  vim.fn.confirm = function() return 2 end
  keys('2GmmjmmD')
  assert_eq(vim.tbl_count(state.files.selected_nodes), 2)
  vim.fn.confirm = confirm
  keys('UGD')
  assert_eq(#prompts, 1)
  assert_eq(vim.fn.filereadable(fixture .. '/alpha/a.txt'), 1)
  assert_eq(vim.fn.filereadable(fixture .. '/beta/b.txt'), 1)
  assert_eq(vim.fn.filereadable(fixture .. '/top.txt'), 0)
end)

run('folded selections are dropped and Visual D sends one trash batch', function(fixture)
  local prompts = setup_delete(true)
  files.find_file(fixture .. '/alpha')
  keys('jmmh')
  assert_eq(next(state.files.selected_nodes), nil)
  local removed = vim.fn.bufadd(fixture .. '/alpha/a.txt')
  local kept = vim.fn.bufadd(fixture .. '/beta/b.txt')
  local errors = {}
  vim.notify = function(msg) errors[#errors + 1] = msg end
  local system = vim.system
  local batches = {}
  vim.system = function(cmd, ...)
    if cmd[1] ~= 'q-trash' then return system(cmd, ...) end
    batches[#batches + 1] = cmd
    vim.fn.delete(fixture .. '/alpha', 'rf')
    return { wait = function() return { code = 1, stderr = 'beta failed' } end }
  end
  keys('VjD')
  assert_eq(#prompts, 1)
  assert_truthy(prompts[1]:find('Trash 2 items', 1, true))
  assert_truthy(h.eq(batches, { { 'q-trash', 'rm', '-rf', fixture .. '/alpha', fixture .. '/beta' } }), dump(batches))
  assert_eq(#errors, 1)
  assert_eq(vim.api.nvim_buf_is_valid(removed), false)
  assert_eq(vim.api.nvim_buf_is_valid(kept), true)
  assert_eq(vim.fn.filereadable(fixture .. '/beta/b.txt'), 1)
  vim.api.nvim_buf_delete(kept, { force = true })
end)

-- ============================================================================
-- summary
-- ============================================================================

io.write(string.format('\n%s passed, %s failed\n',
  color.green .. tostring(passed) .. color.reset,
  (failed > 0 and color.red or color.green) .. tostring(failed) .. color.reset))

if failed > 0 then os.exit(1) end
