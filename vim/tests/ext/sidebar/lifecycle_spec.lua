-- Source transitions and delayed callbacks with real sidebar buffers/windows.
-- Usage: cd vim && nvim --headless -u NONE -i NONE -n -l tests/ext/sidebar/lifecycle_spec.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h:h:h')
vim.opt.runtimepath:prepend(root .. '/vim')
local h = dofile(root .. '/vim/tests/ext/sidebar/helpers.lua')
local r = h.make_runner()
package.loaded['lu5je0.ext.env-keeper'] = {
  get = function(_, default)
    return default
  end,
  set = function() end,
}

local pending, requests = {}, {}
local image_jobs = {}
local copied_text
package.loaded['lu5je0.core.clipboard'] = { set = function(value) copied_text = value end }
local original_system = vim.system
vim.system = function(args, opts, callback)
  local task = { args = args, opts = opts, callback = callback, killed = false }
  local job = {
    kill = function()
      task.killed = true
    end,
  }
  if args[1] == 'magick' or args[1] == 'head' then
    job.is_closing = function() return task.killed end
    local name = vim.fs.basename(args[1] == 'magick' and args[2] or args[4])
    image_jobs[name] = image_jobs[name] or {}
    table.insert(image_jobs[name], task)
  elseif args[2] == 'stash' then
    pending[#pending + 1] = task
  else
    vim.schedule(function()
      callback { code = 0, stdout = '', stderr = '' }
    end)
  end
  return job
end
local original_clients, original_request = vim.lsp.get_clients, vim.lsp.buf_request
vim.lsp.get_clients = function()
  return { { server_capabilities = { documentSymbolProvider = true } } }
end
vim.lsp.buf_request = function(buf, _, _, callback)
  local request = { buf = buf, callback = callback, cancelled = false }
  requests[#requests + 1] = request
  return {}, function()
    request.cancelled = true
  end
end

local state = require('lu5je0.ext.sidebar.state')
local tabs = require('lu5je0.ext.sidebar.tabs')
local sidebar = require('lu5je0.ext.sidebar')
local lifecycle = require('lu5je0.ext.sidebar.lifecycle')
local symbols = require('lu5je0.ext.sidebar.sources.symbols')
sidebar.setup()
local initial_tab = vim.api.nvim_get_current_tabpage()
local fixture = vim.fn.tempname() .. '-lifecycle'
vim.fn.mkdir(fixture .. '/.git', 'p')
fixture = assert(vim.uv.fs_realpath(fixture))
vim.fn.writefile({ 'one', 'two', 'three' }, fixture .. '/demo.txt')

local function drain()
  vim.wait(80, function()
    return false
  end, 5)
end
local function text()
  return vim.api.nvim_buf_get_lines(state.buf, 0, -1, false)
end
local function open(id, opts)
  sidebar.open_tab(tabs.index_of(id), vim.tbl_extend('force', { no_toggle = true }, opts or {}))
end
local function result(name)
  return { { name = name, kind = 12, range = { start = { line = 0, character = 0 }, ['end'] = { line = 1, character = 0 } } } }
end
local function run(name, fn)
  r.run(name, function()
    vim.cmd('tabnew')
    vim.cmd.tcd(fixture)
    vim.cmd.edit(fixture .. '/demo.txt')
    local source_win = vim.api.nvim_get_current_win()
    pending, requests = {}, {}
    fn(source_win)
  end)
  vim.api.nvim_set_current_tabpage(initial_tab)
  for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
    if tab ~= initial_tab then
      vim.cmd('tabclose! ' .. vim.api.nvim_tabpage_get_number(tab))
    end
  end
  drain()
end

r.group('source lifecycle')

run('Symbols uses the shared fold keys and keeps them scoped to tree tabs', function(source_win)
  open('symbols', { source_win = source_win })
  local function node(name, children)
    local symbol = result(name)[1]
    symbol.children = children
    return symbol
  end
  requests[#requests].callback(nil, {
    node('branch', { node('nested', { node('leaf') }) }),
    node('other', { node('sibling') }),
  })
  drain()
  local function names()
    return vim.tbl_map(function(item) return item.node.name end, state.symbols.display_items)
  end
  vim.cmd('normal ggzRzC')
  r.assert_eq(names(), { 'branch', 'other', 'sibling' })
  r.assert_eq(vim.fn.line('.'), 1)
  vim.cmd('normal zozo')
  r.assert_eq(names(), { 'branch', 'nested', 'other', 'sibling' })
  vim.cmd('normal zO2jzozO')
  r.assert_eq(vim.api.nvim_get_current_win(), state.win)
  r.assert_eq(names(), { 'branch', 'nested', 'leaf', 'other', 'sibling' })
  vim.cmd('normal zC')
  r.assert_eq(names(), { 'branch', 'nested', 'other', 'sibling' })
  r.assert_eq(vim.fn.line('.'), 2)
  vim.cmd('normal zM')
  r.assert_eq(names(), { 'branch', 'other' })
  open('buffers')
  for _, key in ipairs { 'zo', 'zc', 'zO', 'zC', 'zR', 'zM' } do
    r.assert_eq(vim.fn.maparg(key, 'n'), '')
  end
end)

run('source locate dispatch preserves Files, Buffers and Symbols targets', function(source_win)
  sidebar.locate_in_tab(tabs.index_of('files'))
  r.assert_eq(state.files.display_items[vim.api.nvim_win_get_cursor(state.win)[1]].node.abs_path, fixture .. '/demo.txt')
  vim.api.nvim_set_current_win(source_win)
  sidebar.locate_in_tab(tabs.index_of('buffers'))
  local item = state.buffers.display_items[vim.api.nvim_win_get_cursor(state.win)[1]]
  r.assert_eq(item.node.buf, vim.api.nvim_win_get_buf(source_win))
  vim.api.nvim_set_current_win(source_win)
  sidebar.locate_in_tab(tabs.index_of('symbols'))
  requests[#requests].callback(nil, result('located'))
  drain()
  r.assert_eq(state.symbols.nodes[1].name, 'located')
end)

run('file keys follow the selected path across Files, Buffers and Symbols', function(source_win)
  local files = require('lu5je0.ext.sidebar.sources.files')
  local path = fixture .. '/two names/demo.txt'
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  vim.fn.writefile({ 'another demo' }, path)
  open('files')
  files.find_file(path)
  vim.cmd([[normal \fb]])
  r.assert_eq(state.active_tab_idx, tabs.index_of('files'))
  r.assert_eq(vim.fn.bufnr(path), -1)

  local buf = vim.fn.bufadd(path)
  vim.bo[buf].buflisted = true
  vim.fn.bufload(buf)
  vim.cmd([[normal \fb]])
  r.assert_eq(state.active_tab_idx, tabs.index_of('buffers'))
  r.assert_eq(state.buffers.display_items[vim.fn.line('.')].node.buf, buf)
  for _, case in ipairs { { 'yn', 'demo.txt' }, { 'yp', path }, { 'yP', 'two names/demo.txt' } } do
    copied_text = nil
    vim.cmd.normal(case[1])
    r.assert_eq(copied_text, case[2])
  end
  vim.cmd([[normal \fe]])
  r.assert_eq(state.files.display_items[vim.fn.line('.')].node.abs_path, path)
  local get_clients = vim.lsp.get_clients
  vim.lsp.get_clients = function() return {} end
  vim.cmd([[normal \fs]])
  vim.lsp.get_clients = get_clients
  r.assert_eq(state.active_tab_idx, tabs.index_of('symbols'))
  r.assert_eq(vim.api.nvim_win_get_buf(source_win), buf)
  r.assert_eq(state.symbols.target_buf, buf)
  r.assert_eq(#requests, 0)
  vim.api.nvim_exec_autocmds('LspAttach', { group = 'sidebar', buffer = buf })
  drain()
  r.assert_eq(requests[#requests].buf, buf)
  requests[#requests].callback(nil, result('demo'))
  drain()
  r.assert_eq(vim.fn.maparg('gx', 'n', false, true).buffer == 1, false)
  vim.cmd([[normal \fe]])
  r.assert_eq(state.active_tab_idx, tabs.index_of('files'))
  r.assert_eq(state.files.display_items[vim.fn.line('.')].node.abs_path, path)
end)

run('Buffers ignores unnamed entries and gx passes a single path to the system opener', function()
  local empty = vim.api.nvim_create_buf(true, false)
  open('buffers')
  local buffers = require('lu5je0.ext.sidebar.sources.buffers')
  buffers.locate_buffer(empty)
  copied_text = nil
  vim.cmd([[normal ynypyP\fe]])
  r.assert_eq(copied_text, nil)
  r.assert_eq(state.active_tab_idx, tabs.index_of('buffers'))
  buffers.locate_buffer(vim.fn.bufnr(fixture .. '/demo.txt'))
  local system, opened = vim.system
  vim.system = function(args, opts) opened = { args[2], #args, opts.detach } end
  vim.cmd.normal('gx')
  vim.system = system
  r.assert_eq(opened, { fixture .. '/demo.txt', 2, true })
  vim.api.nvim_buf_delete(empty, { force = true })
end)

run('Undo locates its source in Changes and Files', function(source_win)
  open('undo', { source_win = source_win })
  require('lu5je0.ext.sidebar.sources.git_changes').update_sections_from_stdout(state.git_changes, ' M a.txt\0 M demo.txt\0')
  vim.cmd([[normal \gs]])
  r.assert_eq(state.git_changes.display_items[vim.fn.line('.')].node.rel_path, 'demo.txt')
  open('undo', { source_win = source_win })
  vim.cmd([[normal \fe]])
  r.assert_eq(state.files.display_items[vim.fn.line('.')].node.abs_path, fixture .. '/demo.txt')
end)

run('newer Symbols requests win when responses arrive in reverse order', function(source_win)
  open('symbols', { source_win = source_win })
  local older = requests[#requests]
  symbols.request_symbols { source_win = source_win }
  local newer = requests[#requests]
  r.assert_truthy(older.cancelled)
  newer.callback(nil, result('newer'))
  older.callback(nil, result('older'))
  drain()
  r.assert_eq(state.symbols.nodes[1].name, 'newer')
end)

run('Symbols → Files → Symbols rejects the previous visit response', function(source_win)
  open('symbols', { source_win = source_win })
  local older = requests[#requests]
  open('files')
  open('symbols', { source_win = source_win })
  requests[#requests].callback(nil, result('current visit'))
  older.callback(nil, result('previous visit'))
  drain()
  r.assert_truthy(older.cancelled)
  r.assert_eq(state.symbols.nodes[1].name, 'current visit')
end)

for _, cached in ipairs { false, true } do
  for _, locate in ipairs { false, true } do
    run(('Symbols entry renders %s before an LSP response (%s)'):format(cached and 'cached symbols' or 'empty state', locate and 'locate' or 'switch'), function(source_win)
      if cached then
        open('symbols', { source_win = source_win })
        requests[#requests].callback(nil, result('cached symbol'))
        drain()
      end
      open('files')
      r.assert_truthy(table.concat(text(), '\n'):find('demo.txt', 1, true))
      if locate then
        vim.api.nvim_set_current_win(source_win)
        sidebar.locate_in_tab(tabs.index_of('symbols'))
      else
        open('symbols', { source_win = source_win })
      end
      local lines = table.concat(text(), '\n')
      r.assert_truthy(not lines:find('demo.txt', 1, true), 'Symbols must synchronously replace Files content')
      r.assert_truthy(lines:find(cached and 'cached symbol' or 'No symbols', 1, true))
    end)
  end
end

run('Buffers delayed refresh cannot overwrite Files after switching', function()
  open('buffers')
  vim.api.nvim_exec_autocmds('BufAdd', { buffer = state.buf })
  open('files')
  local before = text()
  drain()
  r.assert_eq(text(), before)
end)

run('gs follows the selected Files entry on first entry and through closed Changes folds', function()
  local files = require('lu5je0.ext.sidebar.sources.files')
  local changes = require('lu5je0.ext.sidebar.sources.git_changes')
  vim.fn.mkdir(fixture .. '/src', 'p')
  vim.fn.writefile({ 'nested' }, fixture .. '/src/demo.txt')
  open('files')
  changes.update_sections_from_stdout(state.git_changes, ' M src/a.txt\0?? src/demo.txt\0M  demo.txt\0')
  local function locate(path)
    files.find_file(fixture .. '/' .. path)
    vim.cmd([[normal \gs]])
    r.assert_eq(state.active_tab_idx, tabs.index_of('git_changes'))
    local line = vim.fn.line('.')
    r.assert_eq(changes.find_section_for_line(line), 'changes')
    r.assert_eq(state.git_changes.display_items[line].node.rel_path, path)
  end
  locate('demo.txt')
  vim.cmd('normal ggzC')
  open('files')
  locate('src/demo.txt')
end)

run('gs falls back to the first change without adding the unchanged Files entry', function()
  sidebar.locate_in_tab(tabs.index_of('files'))
  local changes = require('lu5je0.ext.sidebar.sources.git_changes')
  changes.update_sections_from_stdout(state.git_changes, ' M other.txt\0')
  vim.cmd([[normal \gs]])
  r.assert_eq(state.git_changes.display_items[vim.fn.line('.')].node.rel_path, 'other.txt')
  r.assert_eq(#state.git_changes.sections.changes, 1)
end)

run('Changes pending locate cannot overwrite Files', function()
  open('git_changes')
  state.git_changes.sections = {}
  sidebar.locate_in_tab(tabs.index_of('git_changes'))
  open('files')
  local before = text()
  drain()
  r.assert_eq(text(), before)
end)

run('Changes cancels stash work and ignores its late callback after leaving', function()
  open('git_changes')
  require('lu5je0.ext.sidebar.sources.git_changes').reload_stash_list()
  local task = pending[#pending]
  r.assert_eq(task.opts.cwd, fixture)
  open('files')
  task.callback { code = 0, stdout = 'stash@{0}\0old stash\n' }
  drain()
  r.assert_truthy(task.killed)
  r.assert_eq(state.git_changes._stash_entries, nil)
end)

local function stash_row()
  vim.fn.mkdir(fixture .. '/.git/logs/refs', 'p')
  vim.fn.writefile({ 'fixture stash' }, fixture .. '/.git/logs/refs/stash')
  require('lu5je0.ext.sidebar.sources.git_changes').render()
  for line, item in ipairs(state.git_changes.display_items) do
    if item.section == 'stashes' and item._is_section then
      return line
    end
  end
  error('missing Stashes section')
end

run('Changes and Files act on the last directory in a compressed path', function()
  local rel = 'nix/nixos/pkgs/kimpanel'
  local dir = fixture .. '/' .. rel
  vim.fn.mkdir(dir, 'p')
  vim.fn.writefile({}, dir .. '/default.nix')
  open('git_changes')
  drain()
  local changes = require('lu5je0.ext.sidebar.sources.git_changes')
  changes.update_sections_from_stdout(state.git_changes, ' M ' .. rel .. '/default.nix\0')
  changes.render()
  vim.api.nvim_set_current_win(state.win)
  vim.api.nvim_win_set_cursor(state.win, { 2, 0 })

  local function check_yanks()
    r.assert_truthy(vim.api.nvim_get_current_line():find(rel, 1, true))
    for _, case in ipairs({ { 'yp', dir }, { 'yP', rel }, { 'yn', 'kimpanel' } }) do
      copied_text = nil
      vim.cmd.normal(case[1])
      r.assert_eq(copied_text, case[2])
    end
  end

  check_yanks()
  vim.cmd('normal zCzO')
  check_yanks()
  state.files.compress_dirs = true
  vim.cmd.normal(vim.api.nvim_replace_termcodes('<leader>fe', true, false, true))
  r.assert_eq(state.active_tab_idx, tabs.index_of('files'))
  check_yanks()
  local files = require('lu5je0.ext.sidebar.sources.files')
  vim.api.nvim_win_set_cursor(state.win, { 1, 0 })
  files.find_file(fixture .. '/nix/nixos')
  check_yanks()
  vim.cmd('normal yy')
  r.assert_eq(state.files._clipboard.paths, { dir })
  vim.cmd('normal cd')
  r.assert_eq(vim.fn.getcwd(), dir)
end)

run('t opens a terminal in the selected Changes directory or file parent and ignores headings', function()
  open('git_changes')
  drain()
  local changes = require('lu5je0.ext.sidebar.sources.git_changes')
  vim.fn.mkdir(fixture .. '/src dir', 'p')
  changes.update_sections_from_stdout(state.git_changes, ' M src dir/demo.txt\0')
  changes.render()
  vim.api.nvim_set_current_win(state.win)
  local calls = {}
  local terminal = package.loaded['lu5je0.ext.terminal']
  package.loaded['lu5je0.ext.terminal'] = {
    send_to_terminal = function(cmd, opts)
      calls[#calls + 1] = { cmd, opts.go_back }
    end,
  }
  for line = 1, 3 do
    vim.api.nvim_win_set_cursor(state.win, { line, 0 })
    vim.cmd('normal t')
  end
  package.loaded['lu5je0.ext.terminal'] = terminal
  local cd = 'cd ' .. vim.fn.shellescape(fixture .. '/src dir')
  r.assert_eq(calls, { { cd, 0 }, { cd, 0 } })
end)

run('zC closes the Changes directory and descendants within its open section', function()
  open('git_changes')
  drain()
  local changes = require('lu5je0.ext.sidebar.sources.git_changes')
  local ts = state.git_changes
  changes.update_sections_from_stdout(ts, ' M a/nested/deep/f\0 M a/g\0 M b/f\0 M root\0')
  changes.render()
  vim.api.nvim_set_current_win(state.win)
  local function goto_path(path)
    for i, item in ipairs(ts.display_items) do
      if item.node.abs_path == fixture .. '/' .. path then
        vim.api.nvim_win_set_cursor(state.win, { i, 0 })
        return
      end
    end
    error('missing ' .. path)
  end
  local function current()
    return ts.display_items[vim.api.nvim_win_get_cursor(state.win)[1]]
  end

  goto_path('a/nested/deep/f')
  vim.cmd('normal zO')
  r.assert_eq(vim.api.nvim_get_current_win(), state.win)
  r.assert_eq(current().node.rel_path, 'a/nested/deep/f')
  vim.cmd('normal zC')
  r.assert_eq(current().node.name, 'nested')
  r.assert_eq(current().node.expanded, false)
  r.assert_eq(current().node.children[1].expanded, false)
  r.assert_eq(current().parent.node.name, 'a')
  r.assert_eq(current().parent.node.expanded, true)
  goto_path('a')
  vim.cmd('normal zC')
  r.assert_eq(current().node.name, 'a')
  r.assert_eq(current().node.expanded, false)
  r.assert_eq(ts._expanded.changes, true)
  r.assert_eq(current().node.children[1].expanded, false)
  r.assert_eq(current().node.children[1].children[1].expanded, false)
  r.assert_eq(ts.display_items[1].node.children[2].expanded, true)
  vim.cmd('normal zO')
  r.assert_eq(current().node.children[1].expanded, true)
  r.assert_eq(current().node.children[1].children[1].expanded, true)
  goto_path('a/nested/deep/f')
  vim.cmd('normal zR')
  r.assert_eq(ts._expanded.unstaged, false)
  r.assert_eq(current().node.rel_path, 'a/nested/deep/f')
end)

run('fold keys stay within Changes, Staged and Stashes including lazy loads', function()
  open('git_changes')
  drain()
  local changes = require('lu5je0.ext.sidebar.sources.git_changes')
  local ts = state.git_changes
  changes.update_sections_from_stdout(ts, 'M  staged/f\0 M unstaged/f\0?? untracked/f\0')
  stash_row()
  vim.api.nvim_set_current_win(state.win)
  vim.cmd('normal 3G')
  local function current_path()
    return ts.display_items[vim.api.nvim_win_get_cursor(state.win)[1]].node.rel_path
  end
  local path = current_path()
  r.assert_truthy(path)
  vim.cmd('normal zR')
  r.assert_eq(current_path(), path)
  local function goto_section(name)
    for i, item in ipairs(ts.display_items) do
      if item._is_section and item.section == name then
        vim.api.nvim_win_set_cursor(state.win, { i, 0 })
        return
      end
    end
    error('missing section ' .. name)
  end
  local function check_sections(staged, stashes)
    r.assert_eq(ts._expanded, {
      changes = true, staged = staged, unstaged = false, untracked = false, stashes = stashes,
    })
  end
  check_sections(false, false)
  goto_section('staged')
  vim.cmd('normal zR')
  check_sections(true, false)
  vim.cmd('normal zC')
  check_sections(false, false)
  r.assert_eq(ts.display_items[vim.fn.line('.')].node.children[1].expanded, false)
  vim.cmd('normal zO')
  check_sections(true, false)
  vim.cmd('normal 2j')
  r.assert_eq(current_path(), 'staged/f')
  r.assert_eq(#pending, 0)

  goto_section('stashes')
  vim.cmd('normal zR')
  check_sections(true, true)
  vim.cmd('normal zC')
  check_sections(true, false)
  pending[1].callback { code = 0, stdout = 'stash@{0}\0one\nstash@{1}\0two\n' }
  drain()
  r.assert_eq(#pending, 1)
  for _, entry in ipairs(ts._stash_entries) do r.assert_truthy(not entry.expanded) end

  vim.cmd('normal zo')
  r.assert_eq(#pending, 2)
  pending[2].callback { code = 0, stdout = 'stash@{0}\0one\nstash@{1}\0two\n' }
  drain()
  vim.cmd('normal jzo')
  r.assert_eq(#pending, 3)
  pending[3].callback { code = 0, stdout = 'M\tdir/file\n' }
  drain()
  r.assert_eq(ts._stash_entries[1].expanded, true)
  r.assert_eq(ts._stash_entries[1].children[1].expanded, false)

  goto_section('stashes')
  vim.cmd('normal zO')
  r.assert_eq(#pending, 4)
  pending[4].callback { code = 0, stdout = 'M\tdir/file\n' }
  drain()
  for _, entry in ipairs(ts._stash_entries) do
    r.assert_eq(entry.expanded, true)
    r.assert_eq(entry.children[1].expanded, true)
  end
  vim.cmd('normal jzC')
  check_sections(true, true)
  r.assert_eq(ts._stash_entries[1].expanded, false)
  r.assert_eq(ts._stash_entries[1].children[1].expanded, false)
  r.assert_eq(ts._stash_entries[2].children[1].expanded, true)
end)

for _, kind in ipairs { 'list', 'empty cached list', 'files' } do
  local files = kind == 'files'
  run(('cancelled stash %s can be expanded and loaded after returning'):format(kind), function()
    open('git_changes')
    drain()
    local changes = require('lu5je0.ext.sidebar.sources.git_changes')
    local row = stash_row()
    if kind == 'empty cached list' then
      state.git_changes._stash_entries = {}
    end
    vim.api.nvim_win_set_cursor(state.win, { row, 0 })
    changes.open_node()
    if files then
      pending[#pending].callback { code = 0, stdout = 'stash@{0}\0fixture stash\n' }
      drain()
      vim.api.nvim_win_set_cursor(state.win, { row + 1, 0 })
      changes.open_node()
    end
    local interrupted = pending[#pending]
    open('files')
    open('git_changes')
    r.assert_truthy(interrupted.killed)
    local retry_row = files and row + 1 or row
    local item = state.git_changes.display_items[retry_row]
    r.assert_truthy(not item.node.expanded, 'cancelled loading must leave a retryable collapsed node')
    vim.api.nvim_win_set_cursor(state.win, { retry_row, 0 })
    local count = #pending
    changes.open_node()
    r.assert_eq(#pending, count + 1)
    local output = files and 'M\tdemo.txt\n' or 'stash@{0}\0fixture stash\n'
    interrupted.callback { code = 0, stdout = output }
    pending[#pending].callback { code = 0, stdout = output }
    drain()
    local lines = table.concat(text(), '\n')
    r.assert_truthy(lines:find(files and 'demo.txt' or 'fixture stash', 1, true))
  end)
end

run('closing the Files filter prompt or leaving Files cleans up its resources', function()
  open('files')
  local function open_prompt()
    vim.fn.maparg('f', 'n', false, true).callback()
    local win = state.files.filter_prompt.win
    return win, vim.api.nvim_win_get_buf(win)
  end
  local win, buf = open_prompt()
  vim.api.nvim_win_close(win, true)
  drain()
  r.assert_eq(state.files.filter_prompt, nil)
  r.assert_eq(state.files.display_items[1].type, 'root')
  r.assert_truthy(not vim.api.nvim_buf_is_valid(buf))

  win, buf = open_prompt()
  open('buffers')
  drain()
  r.assert_eq(state.files.filter_prompt, nil)
  r.assert_truthy(not vim.api.nvim_win_is_valid(win))
  r.assert_truthy(not vim.api.nvim_buf_is_valid(buf))
end)

run('Files [c and ]c navigate git changes and skip ignored files', function()
  for _, name in ipairs({ 'a.txt', 'b.txt', 'c.txt' }) do
    vim.fn.writefile({}, fixture .. '/' .. name)
  end
  open('files')
  local files = require('lu5je0.ext.sidebar.sources.files')
  state.files.git_status_map = files._build_git_status_map('M  a.txt\0!! b.txt\0 M c.txt\0')
  files.find_file(fixture .. '/a.txt')
  local function jump(keys)
    vim.api.nvim_feedkeys(keys, 'xt', false)
    return state.files.display_items[vim.api.nvim_win_get_cursor(state.win)[1]].node.name
  end
  r.assert_eq(jump(']c'), 'c.txt')
  r.assert_eq(jump('[c'), 'a.txt')
  r.assert_eq(jump(']g'), 'c.txt')
  r.assert_eq(jump('[g'), 'a.txt')
  open('buffers')
  r.assert_eq(vim.fn.maparg(']c', 'n'), '')
  r.assert_eq(vim.fn.maparg('[c', 'n'), '')
end)

run('Space in Files strips CRLF from the preview and preserves literal carriage returns', function()
  local path = fixture .. '/crlf.txt'
  vim.fn.writefile({ 'first\r', 'literal\rreturn\r', 'last\r' }, path, 'b')
  open('files')
  require('lu5je0.ext.sidebar.sources.files').find_file(path)
  vim.api.nvim_feedkeys(' ', 'xt', false)
  vim.fn.delete(path)

  local popup = assert(require('lu5je0.core.ui').current_popup, 'Space must open a file preview')
  local buf = vim.api.nvim_win_get_buf(popup.winid)
  r.assert_eq(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { 'first', 'literal\rreturn', 'last\r' })
end)

run('follow preview reuses neighboring images and cancels obsolete conversions', function()
  local files = { '1.png', '2.png', '2.txt', '3.png', '4.png' }
  for _, name in ipairs(files) do vim.fn.writefile({}, fixture .. '/' .. name) end
  open('files')
  local rows = {}
  for row, item in ipairs(state.files.display_items) do
    if item.node then rows[item.node.name] = row end
  end
  local function move(name)
    vim.api.nvim_win_set_cursor(state.win, { assert(rows[name]), 0 })
    vim.api.nvim_exec_autocmds('CursorMoved', { buffer = state.buf })
  end
  local preview = require('lu5je0.ext.sidebar.actions.preview')
  move('2.png')
  preview.toggle()
  r.assert_eq(vim.tbl_count(image_jobs), 1)
  preview.toggle_follow()
  r.assert_eq(vim.tbl_count(image_jobs), 3)
  r.assert_eq(#image_jobs['2.png'], 1)
  local first = image_jobs['1.png'][1]
  local third = image_jobs['3.png'][1]
  move('2.txt')
  r.assert_truthy(first.killed)
  move('3.png')
  r.assert_eq(#image_jobs['3.png'], 1)
  r.assert_truthy(not third.killed)
  local png = vim.base64.decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a6ioAAAAASUVORK5CYII=')
  local set_image, placement = vim.ui.img.set, nil
  vim.ui.img.set = function(bytes, opts)
    placement = opts
    return set_image(bytes, opts)
  end
  third.callback({ code = 0, stdout = png })
  drain()
  vim.ui.img.set = set_image
  r.assert_truthy(placement and not placement.width and not placement.height, 'show a 1px image at native size')
  local win = require('lu5je0.core.ui').current_popup.winid
  local origin = vim.fn.screenpos(win, 1, 1)
  r.assert_eq(placement.row, origin.row + math.floor(vim.api.nvim_win_get_height(win) / 2))
  r.assert_eq(placement.col, origin.col + math.floor(vim.api.nvim_win_get_width(win) / 2))
  move('4.png')
  move('3.png')
  r.assert_eq(#image_jobs['3.png'], 1)
  vim.fn.writefile({ 'changed' }, fixture .. '/3.png')
  move('4.png')
  r.assert_eq(#image_jobs['3.png'], 2)
  preview.stop()
  r.assert_truthy(image_jobs['3.png'][2].killed and image_jobs['4.png'][1].killed)
  first.callback({ code = 0, stdout = png })
  drain()
  r.assert_eq(require('lu5je0.core.ui').current_popup, nil)
end)

run('Space previews SVG as an image without a frame selector', function()
  local name = 'icon.svg'
  local path = fixture .. '/' .. name
  vim.fn.writefile({ '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"/>' }, path)
  open('files')
  require('lu5je0.ext.sidebar.sources.files').find_file(path)
  local executable = vim.fn.executable
  vim.fn.executable = function(cmd)
    return cmd == 'magick' and 1 or executable(cmd)
  end
  vim.api.nvim_feedkeys(' ', 'xt', false)
  vim.fn.executable = executable
  local job = assert(image_jobs[name], 'expected conversion of the original SVG path')[1]
  r.assert_eq(job.args[1], 'magick')
  r.assert_eq(job.args[2], path)
  r.assert_eq(job.args[#job.args], 'png:-')
end)

run('Space reuses a converted image after closing and invalidates replaced files', function()
  local name = 'cached.png'
  local path = fixture .. '/' .. name
  vim.fn.writefile({}, path)
  open('files')
  require('lu5je0.ext.sidebar.sources.files').find_file(path)
  local preview = require('lu5je0.ext.sidebar.actions.preview')
  local executable = vim.fn.executable
  vim.fn.executable = function(cmd)
    return cmd == 'magick' and 1 or executable(cmd)
  end
  vim.api.nvim_feedkeys(' ', 'xt', false)
  vim.fn.executable = executable
  local jobs = assert(image_jobs[name])
  local png = vim.base64.decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a6ioAAAAASUVORK5CYII=')
  jobs[1].callback({ code = 0, stdout = png })
  drain()
  preview.stop()
  vim.api.nvim_feedkeys(' ', 'xt', false)
  r.assert_eq(#jobs, 1)
  preview.stop()
  vim.fn.writefile({ 'replacement' }, path)
  vim.api.nvim_feedkeys(' ', 'xt', false)
  r.assert_eq(#jobs, 2)
end)

run('missing ImageMagick keeps a large PNG out of the terminal', function()
  local name = 'large.png'
  local path = fixture .. '/' .. name
  local fd = assert(vim.uv.fs_open(path, 'w', 420))
  assert(vim.uv.fs_ftruncate(fd, 1024 * 1024 + 1))
  assert(vim.uv.fs_close(fd))
  open('files')
  require('lu5je0.ext.sidebar.sources.files').find_file(path)
  local executable = vim.fn.executable
  vim.fn.executable = function(cmd)
    return cmd == 'magick' and 0 or executable(cmd)
  end
  vim.api.nvim_feedkeys(' ', 'xt', false)
  vim.fn.executable = executable
  r.assert_eq(image_jobs[name], nil)
  local buf = require('lu5je0.core.ui').get_preview_buf()
  r.assert_truthy(vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]:find('magick', 1, true))
end)

run('large PNG Space previews over SSH warm the next row after displaying the current one', function()
  local first, next_name = 'remote-1.png', 'remote-2.png'
  local header = '\137PNG\r\n\26\n\0\0\0\13IHDR' .. string.char(0, 0, 15, 0, 0, 0, 8, 112)
  for _, name in ipairs { first, next_name } do
    local fd = assert(vim.uv.fs_open(fixture .. '/' .. name, 'w', 420))
    assert(vim.uv.fs_write(fd, header, 0))
    assert(vim.uv.fs_ftruncate(fd, 9 * 1024 * 1024))
    assert(vim.uv.fs_close(fd))
  end

  open('files')
  require('lu5je0.ext.sidebar.sources.files').find_file(fixture .. '/' .. first)
  local executable, ssh = vim.fn.executable, vim.env.SSH_CONNECTION
  vim.env.SSH_CONNECTION = 'fixture'
  vim.fn.executable = function(cmd)
    return cmd == 'magick' and 1 or executable(cmd)
  end
  vim.api.nvim_feedkeys(' ', 'xt', false)
  local first_job = image_jobs[first] and image_jobs[first][1]
  local next_before_display = image_jobs[next_name]
  if first_job then first_job.callback({ code = 0, stdout = header }) end
  drain()
  vim.fn.executable, vim.env.SSH_CONNECTION = executable, ssh

  r.assert_truthy(first_job)
  local width, height = first_job.args[5]:match('^(%d+)x(%d+)>$')
  r.assert_truthy(tonumber(width) <= 640 and tonumber(height) <= 640)
  r.assert_eq(next_before_display, nil)
  r.assert_truthy(image_jobs[next_name] and not image_jobs[next_name][1].killed)
end)

run('History preview reopening ignores old BufLeave and switching releases the float', function()
  state.history.loaded = true
  state.history.commits = { { hash = 'abcdef1', short_hash = 'abcdef1', author = 'Test', date = '2026-01-01', message = 'fixture', parents = '', files = {} } }
  open('history')
  drain()
  local preview = require('lu5je0.ext.sidebar.actions.preview')
  preview.toggle()
  vim.api.nvim_exec_autocmds('BufLeave', { buffer = state.buf })
  preview.stop()
  preview.toggle()
  drain()
  local p = state.preview
  r.assert_truthy(p.active and p.text_win and vim.api.nvim_win_is_valid(p.text_win))
  local buf = p.text_buf
  open('files')
  r.assert_eq(p.text_win, nil)
  r.assert_truthy(not vim.api.nvim_buf_is_valid(buf))
  open('history')
  preview.toggle()
  local float = state.preview.text_win
  vim.api.nvim_win_close(state.win, true)
  r.assert_eq(state.preview.text_win, nil)
  r.assert_truthy(not vim.api.nvim_win_is_valid(float))
end)

for _, external in ipairs { false, true } do
  run((external and 'external window close' or 'explicit close') .. ' cancels requests, timers and rejects late results', function(source_win)
    open('symbols', { source_win = source_win })
    local ts, request = state.tab(), requests[#requests]
    local ctx = lifecycle.capture()
    symbols.follow(ctx, 1)
    local timer = ts.symbols.follow_timer
    if external then
      vim.api.nvim_win_close(ts.win, true)
    else
      require('lu5je0.ext.sidebar.window').close()
    end
    request.callback(nil, result('closed'))
    drain()
    r.assert_truthy(request.cancelled)
    r.assert_truthy(timer:is_closing())
    r.assert_eq(ts.symbols.follow_timer, nil)
    r.assert_eq(ts.win, nil)
    r.assert_eq(#ts.symbols.nodes, 0)
    r.assert_truthy(not lifecycle.is_current(ctx))
    open('files')
    r.assert_truthy(state:is_open())
  end)
end

run('tabpage leave cancels its source without touching the next tabpage', function(source_win)
  open('symbols', { source_win = source_win })
  local ts, request = state.tab(), requests[#requests]
  local tab = vim.api.nvim_get_current_tabpage()
  vim.cmd('tabnew')
  vim.cmd.edit(fixture .. '/demo.txt')
  open('files')
  local next_state, before = state.tab(), text()
  request.callback(nil, result('old tab'))
  drain()
  r.assert_truthy(request.cancelled)
  r.assert_eq(#ts.symbols.nodes, 0)
  r.assert_eq(text(), before)
  vim.api.nvim_set_current_tabpage(tab)
  requests[#requests].callback(nil, result('resumed'))
  drain()
  r.assert_eq(ts.symbols.nodes[1].name, 'resumed')
  r.assert_eq(#next_state.symbols.nodes, 0)
  vim.cmd('tabclose!')
  r.assert_truthy(ts.disposed)
end)

r.run('E444 preserves the last Sidebar window, context and watchers', function()
  local child = vim.fn.jobstart({ vim.v.progpath, '--headless', '--embed', '-u', 'NONE', '-i', 'NONE', '-n' }, { rpc = true })
  local ok, err = pcall(
    vim.rpcrequest,
    child,
    'nvim_exec_lua',
    [[
    local root, fixture = ...
    vim.opt.runtimepath:prepend(root .. '/vim')
    vim.cmd.cd(fixture)
    require('lu5je0.ext.sidebar').open_tab(1, { no_toggle = true })
    local state = require('lu5je0.ext.sidebar.state')
    local window = require('lu5je0.ext.sidebar.window')
    vim.api.nvim_set_current_win(state.win)
    vim.cmd('only')
    local ts, win = state.tab(), state.win
    local context, generation = ts.source_context, ts.source_generation
    local watchers = ts.files.fs_watchers
    local ok, err = pcall(window.close)
    assert(not ok and tostring(err):find('E444', 1, true), tostring(err))
    assert(state:is_open() and ts.win == win and vim.api.nvim_win_is_valid(win), 'failed close must preserve window ownership')
    assert(ts.source_context == context and ts.source_generation == generation, 'failed close must preserve source context')
    assert(ts.files.fs_watchers == watchers, 'failed close must preserve watchers')
    require('lu5je0.ext.sidebar').focus()
    assert(#vim.api.nvim_tabpage_list_wins(0) == 1, 'focus must not create a duplicate Sidebar')
    vim.cmd('belowright new')
    window.close()
    assert(not state:is_open() and not vim.api.nvim_win_is_valid(win))
  ]],
    { root, fixture }
  )
  vim.fn.jobstop(child)
  if not ok then
    error(err)
  end
end)

vim.system = original_system
vim.lsp.get_clients, vim.lsp.buf_request = original_clients, original_request
vim.fn.delete(fixture, 'rf')
r.finish()
