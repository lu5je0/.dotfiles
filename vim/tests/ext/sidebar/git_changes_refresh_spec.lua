-- Real worktree changes with no Neovim buffer events and no Files watches.
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h:h:h')
vim.opt.runtimepath:prepend(root .. '/vim')
local h = dofile(root .. '/vim/tests/ext/sidebar/helpers.lua')
local r = h.make_runner()

local git_changes = require('lu5je0.ext.sidebar.sources.git_changes')
local sidebar = require('lu5je0.ext.sidebar')
local tabs = require('lu5je0.ext.sidebar.tabs')
local state = require('lu5je0.ext.sidebar.state')
local preview = require('lu5je0.ext.sidebar.actions.preview')
local original_tab = vim.api.nvim_get_current_tabpage()
local fixture = vim.fn.tempname()
local system = vim.system

local function run(argv, cwd)
  local result = system(argv, { cwd = cwd or fixture, text = true }):wait()
  assert(result.code == 0, result.stderr)
end

local function wait_for(predicate, description)
  assert(vim.wait(3500, predicate, 15), description)
end

local function has_path(section, path)
  return vim.iter(state.git_changes.sections[section] or {}):any(function(entry)
    return entry.path == path
  end)
end

r.run('a deleted cwd leaves directory pages empty until cd restores the sidebar', function()
  local dir = fixture .. '-deleted'
  local original = vim.fn.getcwd()
  vim.fn.mkdir(dir)
  vim.cmd.tabnew()
  vim.cmd.cd(dir)
  assert(vim.uv.fs_rmdir(dir))
  sidebar.setup()
  local function missing()
    r.assert_eq(vim.api.nvim_buf_get_lines(state.buf, 0, -1, false), { '  Directory not found' })
    r.assert_eq(state._index_watcher, nil)
    r.assert_eq(state.files.fs_watchers, {})
    r.assert_eq(state.git_changes.refresh_timer, nil)
    r.assert_eq(state.git_status.running, nil)
    r.assert_eq(state.git_status.timer, nil)
    r.assert_eq(vim.uv.cwd(), nil)
  end
  local ok, err = pcall(function()
    vim.cmd([[normal \gs]])
    missing()
    vim.cmd([[normal \fe]])
    missing()
    require('lu5je0.ext.sidebar.sources.history').open()
    missing()
    vim.api.nvim_exec_autocmds('FocusGained', {})
    vim.cmd('normal r')
    missing()
    sidebar.open_tab(tabs.index_of('buffers'))
    assert(#state.buffers.display_items > 0)
    sidebar.open_tab(tabs.index_of('symbols'))
    assert(vim.api.nvim_buf_get_lines(state.buf, 0, 1, false)[1] ~= '  Directory not found')
    sidebar.open_tab(tabs.index_of('undo'))
    assert(#state.undo.display_items > 0)
    sidebar.open_tab(tabs.index_of('files'))
    missing()
  end)
  vim.cmd.cd(original)
  if ok then
    r.assert_eq(state.files.root.abs_path, original)
    assert(state.files.fs_watchers[original])
  end
  vim.cmd.tabclose()
  assert(ok, err)
end)

r.run('refresh recovers when cwd changes without DirChanged', function()
  local dir = fixture .. '-refresh'
  vim.fn.mkdir(dir)
  vim.cmd.tabnew()
  for _, event in ipairs({ 'r', 'FocusGained' }) do
    local child = dir .. '/' .. event
    vim.fn.mkdir(child)
    vim.cmd.tcd(child)
    sidebar.open_tab(tabs.index_of('files'), { no_toggle = true })
    assert(vim.uv.fs_rmdir(child))
    vim.cmd('normal r')
    assert(state.cwd_missing)
    vim.cmd('noautocmd tcd ' .. vim.fn.fnameescape(dir))
    if event == 'r' then
      vim.cmd('normal r')
    else
      vim.api.nvim_exec_autocmds(event, {})
    end
    assert(not state.cwd_missing)
    r.assert_eq(state.files.root.abs_path, dir)
    assert(state.files.fs_watchers[dir])
  end
  vim.cmd.tabclose()
  vim.fn.delete(dir, 'rf')
end)

r.run('losing an open tab directory releases watches and recovers on tcd', function()
  local repo = fixture .. '-tab'
  local dir = repo .. '/sub'
  vim.fn.mkdir(dir, 'p')
  run({ 'git', 'init', '-q' }, repo)
  vim.fn.writefile({ 'first' }, repo .. '/a.txt')
  vim.cmd.tabnew()
  vim.cmd.tcd(dir)
  sidebar.open_tab(tabs.index_of('files'), { no_toggle = true })
  wait_for(function() return has_path('untracked', 'a.txt') end, 'initial status missing')
  local ts = state.tab()
  local index, watch = assert(ts._index_watcher), assert(ts.files.fs_watchers[dir])
  sidebar.open_tab(tabs.index_of('git_changes'))
  local timer = assert(ts.git_changes.refresh_timer)
  local complete, killed, results = nil, false, {}
  vim.system = function(argv, opts, callback)
    if argv[1] ~= 'git' or not vim.tbl_contains(argv, '--porcelain=v1') then return system(argv, opts, callback) end
    complete = callback
    return { kill = function() killed = true end }
  end
  git_changes.refresh(function(success) results[#results + 1] = success end)
  local started = vim.wait(1000, function() return complete ~= nil end)
  vim.system = system
  assert(started, 'Git refresh did not start')
  assert(vim.uv.fs_rmdir(dir))
  vim.api.nvim_exec_autocmds('FocusGained', {})
  assert(killed, 'Git refresh was not cancelled')
  r.assert_eq(results, { false })
  assert(index:is_closing() and watch:is_closing() and timer:is_closing())
  r.assert_eq(ts.files.git_status_map, {})
  r.assert_eq(ts.git_changes.display_items, {})
  r.assert_eq(ts.files.root, nil)
  r.assert_eq(vim.api.nvim_buf_get_lines(ts.buf, 0, -1, false), { '  Directory not found' })
  vim.api.nvim_set_current_tabpage(original_tab)
  assert(not state.cwd_missing)
  vim.api.nvim_set_current_tabpage(ts.tabpage)
  r.assert_eq(vim.api.nvim_buf_get_lines(ts.buf, 0, -1, false), { '  Directory not found' })
  r.assert_eq(ts.git_changes.refresh_timer, nil)
  vim.cmd.tcd(repo)
  wait_for(function() return has_path('untracked', 'a.txt') end, 'Git did not recover')
  assert(ts._index_watcher and ts.git_changes.refresh_timer)
  complete({ code = 0, stdout = '?? stale.txt\0' })
  local drained = false
  vim.schedule(function() drained = true end)
  wait_for(function() return drained end, 'late callback did not run')
  assert(not has_path('untracked', 'stale.txt'))
  r.assert_eq(results, { false })
  vim.cmd.tabclose()
  vim.fn.delete(repo, 'rf')
end)

r.run('gs locates the editor file after initial and stale Git status loads', function()
  local repo = fixture .. '-locate'
  vim.fn.mkdir(repo, 'p')
  run({ 'git', 'init', '-q' }, repo)
  vim.fn.writefile({ 'first' }, repo .. '/a.txt')
  vim.cmd.tabnew()
  vim.cmd.tcd(repo)
  sidebar.setup()
  for _, name in ipairs({ 'b.txt', 'c.txt' }) do
    vim.fn.writefile({ name }, repo .. '/' .. name)
    vim.cmd.edit(name)
    vim.cmd([[normal \gs]])
    wait_for(function()
      local item = state.git_changes.display_items[vim.fn.line('.')]
      return item and item.node.rel_path == name
    end, 'Changes did not locate ' .. name)
    vim.cmd('normal q')
  end
  vim.cmd.tabclose()
  vim.fn.delete(repo, 'rf')
end)

r.run('Changes picks up external additions and edits while visible', function()
  vim.fn.mkdir(fixture .. '/sub/deep', 'p')
  run({ 'git', 'init', '-q' })
  run({ 'sh', '-c', 'printf "original\\n" > sub/deep/tracked.txt' })
  run({ 'git', 'add', '.' })
  run({ 'git', '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid', 'commit', '-qm', 'fixture' })
  local queries = 0
  vim.system = function(argv, ...)
    if argv[1] == 'git' and vim.tbl_contains(argv, '--porcelain=v1') then
      queries = queries + 1
    end
    return system(argv, ...)
  end

  vim.cmd.tabnew()
  vim.cmd.tcd(fixture)
  sidebar.locate_in_tab(tabs.index_of('git_changes'))
  local ts = state.tab()
  local function idle()
    return ts.git_status.stdout ~= nil and not ts.git_status.running and not ts.git_status.timer
  end
  wait_for(idle, 'first Git status did not finish')
  assert(ts._index_watcher and ts._index_watcher:is_active(), 'Git metadata watch is inactive')
  assert(next(ts.files.fs_watchers) == nil, 'the worktree has a Files watch')

  run({ 'sh', '-c', 'printf "first edit\\n" > sub/deep/tracked.txt; printf "added\\n" > sub/deep/new.txt' })
  wait_for(function()
    return has_path('unstaged', 'sub/deep/tracked.txt') and has_path('untracked', 'sub/deep/new.txt')
  end, 'periodic Git status missed external worktree changes')
  local list = table.concat(vim.api.nvim_buf_get_lines(ts.buf, 0, -1, false), '\n')
  assert(list:find('tracked.txt', 1, true) and list:find('new.txt', 1, true), 'Changes list did not redraw')

  for line, item in ipairs(ts.git_changes.display_items) do
    if item._is_section and item.section == 'unstaged' then
      vim.api.nvim_win_set_cursor(ts.win, { line, 0 })
      git_changes.open_node()
      break
    end
  end
  for line, item in ipairs(ts.git_changes.display_items) do
    if item.node.rel_path == 'sub/deep/tracked.txt' and git_changes.find_section_for_line(line) == 'unstaged' then
      vim.api.nvim_win_set_cursor(ts.win, { line, 0 })
      break
    end
  end
  preview.toggle()
  local function preview_contains(text)
    local buf = ts.diff_preview.buf_single or ts.diff_preview.buf_right
    if not buf then return false end
    return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n'):find(text, 1, true) ~= nil
  end
  wait_for(function() return preview_contains('first edit') end, 'unstaged diff did not open')
  local items = ts.git_changes.display_items
  local preview_win = ts.diff_preview.win_single or ts.diff_preview.win_right
  run({ 'sh', '-c', 'printf "next edit!\\n" > sub/deep/swap; touch -r sub/deep/tracked.txt sub/deep/swap; mv sub/deep/swap sub/deep/tracked.txt' })
  wait_for(function() return preview_contains('next edit!') end, 'diff missed an external atomic replacement')
  assert(ts.git_changes.display_items == items, 'the unchanged Git status redrew the Changes list')
  assert((ts.diff_preview.win_single or ts.diff_preview.win_right) == preview_win, 'refresh reopened the diff')

  local timer = ts.git_changes.refresh_timer
  sidebar.open_tab(tabs.index_of('files'))
  assert(timer:is_closing() and not ts.git_changes.refresh_timer, 'leaving Changes kept its timer')
  wait_for(idle, 'Git status did not settle after switching pages')
  local before = queries
  assert(not vim.wait(1300, function() return queries > before end, 20), 'Changes kept querying from Files')
  assert(ts._index_watcher and ts._index_watcher:is_active(), 'switching pages released the Git metadata watch')

  sidebar.open_tab(tabs.index_of('git_changes'))
  timer = ts.git_changes.refresh_timer
  assert(timer and timer:is_active(), 'returning to Changes did not restart the timer')
  sidebar.open_tab(tabs.index_of('git_changes'), { no_toggle = true })
  assert(ts.git_changes.refresh_timer == timer, 'entering the same Changes page started another timer')
  vim.api.nvim_set_current_tabpage(original_tab)
  assert(timer:is_closing() and not ts.git_changes.refresh_timer, 'leaving the Neovim tab kept the Changes timer')
  vim.api.nvim_set_current_tabpage(ts.tabpage)
  timer = ts.git_changes.refresh_timer
  assert(timer and timer:is_active(), 'returning to the Neovim tab did not restart the timer')
  vim.api.nvim_win_close(ts.win, true)
  assert(timer:is_closing() and not ts.git_changes.refresh_timer, 'closing Sidebar kept the Changes timer')
end)

vim.system = system
if vim.api.nvim_get_current_tabpage() ~= original_tab then vim.cmd.tabclose({ bang = true }) end
vim.fn.delete(fixture, 'rf')
r.finish()
