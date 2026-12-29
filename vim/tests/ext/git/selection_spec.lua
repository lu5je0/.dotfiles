-- Real-key regressions for both lazy Git log entry points and picked patches.
-- Usage: cd vim && nvim --headless -u NONE -l tests/ext/git/selection_spec.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h:h:h')
local repo = vim.fn.tempname() .. '-git-selection'
vim.fn.mkdir(repo, 'p')
local children = {}
local passed, failed = 0, 0
local function git(args)
  local cmd = { 'git', '-C', repo }
  vim.list_extend(cmd, args)
  local result = vim.system(cmd, { text = true }):wait()
  assert(result.code == 0, result.stderr)
  return (result.stdout or ''):gsub('%s+$', '')
end
local function write(path, lines)
  vim.fn.mkdir(vim.fn.fnamemodify(repo .. '/' .. path, ':h'), 'p')
  vim.fn.writefile(lines, repo .. '/' .. path)
end
local function commit(message)
  git { 'add', '-A' }
  git { '-c', 'user.name=Test', '-c', 'user.email=test@example.com', 'commit', '-qm', message }
  return git { 'rev-parse', '--short', 'HEAD' }
end
git { 'init', '-q' }
write('demo.txt', { 'alpha', 'unselected source line' })
local first = commit('picked-root')
write('demo.txt', { 'beta', 'unselected source line' })
local middle = commit('skipped-middle')
write('demo.txt', { 'gamma', 'unselected source line' })
write('extra.txt', { 'extra' })
write('中文 name.txt', { 'unicode filename' })
write('nested/dir/one.txt', { 'nested one' })
write('nested/dir/two.txt', { 'nested two' })
local latest = commit('picked-change')
git { 'mv', 'demo.txt', 'renamed.txt' }
local renamed = commit('picked-rename')
git { 'rm', 'extra.txt' }
local deleted = commit('picked-delete')

local function child(kind, mode, via_files)
  local chan = vim.fn.jobstart({ vim.v.progpath, '--headless', '--embed', '-n', '-i', 'NONE', '-u', 'NONE', '--cmd', 'set rtp+=' .. root .. '/vim' }, {
    rpc = true,
    env = { NVIM_LOG_FILE = vim.fn.tempname() },
  })
  assert(chan > 0)
  children[#children + 1] = chan
  local c = {}
  function c.q(code, args)
    return vim.rpcrequest(chan, 'nvim_exec_lua', code, args or {})
  end
  function c.feed(keys)
    keys = keys:gsub('<Mark>', kind == 'project' and 'm' or '<Space>')
    vim.rpcrequest(chan, 'nvim_input', keys)
    -- Use a blocking editor RPC after queuing the typed keys. Async Git output has its own readiness checks.
    c.q('return nil')
  end
  function c.wait(code)
    assert(
      vim.wait(10000, function()
        return c.q(code)
      end, 20),
      'timed out: ' .. code .. '\n' .. c.q([[return vim.api.nvim_exec2('messages',{output=true}).output]])
    )
  end
  c.q(
    [[
    local repo, mode = ...
    -- Exercise the real copy mappings without touching the desktop, even when run standalone.
    local copy, paste = {}, {}
    for _, reg in ipairs({ '+', '*' }) do
      local value = { { '' }, 'v' }
      copy[reg] = function(lines, regtype) value = { lines, regtype } end
      paste[reg] = function() return value end
    end
    vim.g.clipboard = { name = 'git-selection-test', copy = copy, paste = paste }
    vim.g.mapleader = ','
    vim.o.columns, vim.o.lines = 140, 36
    _G.saved_diff_prefs = { line_log_diff_mode = mode, line_log_diff_changes_only = false, sidebar_diff_mode = mode, sidebar_diff_changes_only = false }
    package.loaded['lu5je0.ext.env-keeper'] = {
      get = function(key, default)
        if saved_diff_prefs[key] ~= nil then return saved_diff_prefs[key] end
        return default
      end,
      set = function(key, value) saved_diff_prefs[key] = value end,
    }
    vim.cmd.edit(repo .. '/renamed.txt')
    require('lu5je0.ext.loader').ext_load({
      name = 'git', config = function() require('lu5je0.ext.git').setup() end,
      keys = { { '<leader>gl', mode = { 'n', 'x' } } },
    })
  ]],
    { repo, mode or 'single' }
  )
  if via_files then
    c.q([[
      vim.cmd.cd(...)
      vim.o.timeoutlen = 2000
      vim.keymap.set('n', '<Space><Space>', function() error('global double-Space mapping must not run in History') end)
      require('lu5je0.ext.loader').ext_load({
        name = 'sidebar', config = function() require('lu5je0.ext.sidebar').setup() end,
        keys = { { '<leader>e', mode = { 'n' } } },
      })
    ]], { repo })
    c.feed(',e')
    c.wait([[return require('lu5je0.ext.sidebar.state'):is_open()]])
    c.q([[vim.api.nvim_set_current_win(require('lu5je0.ext.sidebar.state').win)]])
  end
  c.feed(kind == 'line' and 'ggV,gl' or ',gl')
  c.wait(
    kind == 'line' and [[return vim.api.nvim_buf_line_count(0) == 3 and vim.wo.statusline:find('L%%#Number#1%%') ~= nil]]
      or [[return table.concat(vim.api.nvim_buf_get_lines(0,0,-1,false),'\n'):find('picked-root',1,true) ~= nil]]
  )
  c.q([[
    _G.log_win = vim.api.nvim_get_current_win(); _G.log_buf = vim.api.nvim_get_current_buf()
    function preview_wins()
      local wins={}
      for _,w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if vim.w[w].git_selected_diff then wins[#wins+1]=w end
      end
      return wins
    end
    function preview_status()
      local statuses={}
      for _,w in ipairs(preview_wins()) do statuses[#statuses+1]=vim.wo[w].statusline end
      return table.concat(statuses,' | ')
    end
    function tree_win()
      for _,w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if vim.w[w].git_selected_diff_tree then return w end
      end
    end
  ]])
  function c.row(text)
    return c.q(
      [[
      local text = ...
      for i,line in ipairs(vim.api.nvim_buf_get_lines(log_buf,0,-1,false)) do
        if line:find(text,1,true) then return i end
      end
      error('missing log row: '..text)
    ]],
      { text }
    )
  end
  function c.go(text)
    c.feed(c.row(text) .. 'G')
  end
  function c.selected(count)
    if kind == 'project' then
      c.wait(('return vim.tbl_count(require("lu5je0.ext.sidebar.state").history.selected_commits)==%d'):format(count))
      return
    end
    c.wait(([[return vim.wo[log_win].statusline:find(%q,1,true) ~= nil]]):format(count .. ' selected'))
  end
  function c.preview()
    c.wait([=[local wins=preview_wins(); return #wins==1 and not vim.wo[wins[1]].diff and preview_status():find('Selected Diff',1,true)~=nil and not preview_status():find('loading',1,true)]=])
    return c.q([[return table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(preview_wins()[1]),0,-1,false),'\n')]])
  end
  function c.tree_text()
    c.wait([[return tree_win()~=nil and vim.wo[tree_win()].statusline:find('commits',1,true)~=nil]])
    return c.q([[return table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(tree_win()),0,-1,false),'\n')]])
  end
  function c.pick(filename, confirm)
    local row = c.q(
      [[
      local filename=...
      for i,line in ipairs(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(tree_win()),0,-1,false)) do
        if line:find(filename,1,true) then return i end
      end
      error('missing file in tree: '..filename)
    ]],
      { filename }
    )
    c.q([[vim.api.nvim_set_current_win(tree_win())]])
    c.feed(row .. 'G' .. (confirm == false and '' or '<CR>'))
  end
  function c.dual_ready()
    c.wait([=[local wins=preview_wins(); return #wins==2 and vim.wo[wins[1]].diff and vim.wo[wins[2]].diff and not preview_status():find('loading',1,true)]=])
  end
  function c.stop()
    pcall(vim.fn.jobstop, chan)
  end
  return c
end

local function contains(text, part)
  assert(text:find(part, 1, true), 'missing: ' .. part .. '\n' .. text)
end
local function excludes(text, part)
  assert(not text:find(part, 1, true), 'unexpected: ' .. part .. '\n' .. text)
end
local function run(name, fn)
  if vim.env.NVIM_TEST_FILTER and not name:find(vim.env.NVIM_TEST_FILTER, 1, true) then
    return
  end
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
    print('PASS ' .. name)
  else
    failed = failed + 1
    print('FAIL ' .. name .. '\n' .. tostring(err))
  end
  for _, chan in ipairs(children) do
    pcall(vim.fn.jobstop, chan)
  end
  children = {}
end

local function pick_commits(c, names)
  for _, name in ipairs(names) do
    c.go(name)
    c.feed('<Mark>')
  end
  c.selected(#names)
  c.feed('<CR>')
end

local function merge_error(c)
  c.wait([[return tree_win()~=nil and table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(tree_win()),0,-1,false),'\n'):find('Cannot merge selected commits',1,true)~=nil]])
  c.q([[assert(#preview_wins()==0, 'failed merge must not show a partial diff')]])
  return c.tree_text()
end

for _, kind in ipairs { 'project', 'line' } do
  run(kind .. ' log: c and d independently toggle context and layout after lazy entry', function()
    local c = child(kind)
    c.go('picked-change')
    if kind == 'project' then
      c.feed('l')
      c.go('demo.txt')
      c.feed('<Space>')
    end
    c.q([[
      for _, map in ipairs(vim.api.nvim_buf_get_keymap(log_buf, 'n')) do
        assert(map.lhs ~= 'D', 'D must not have a buffer mapping')
      end
    ]])
    for _, expected in ipairs {
      { 'c', 'single', true },
      { 'd', 'dual', true },
      { 'c', 'dual', false },
      { 'd', 'single', false },
      { 'd', 'dual', false },
      { 'c', 'dual', true },
      { 'd', 'single', true },
      { 'c', 'single', false },
    } do
      c.feed(expected[1])
      local check = ([[
        if saved_diff_prefs.line_log_diff_mode ~= %q or saved_diff_prefs.line_log_diff_changes_only ~= %s then return false end
        local count = 0
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          if vim.w[win].git_line_log_diff or vim.w[win].git_project_log_diff then
            count = count + 1
            if vim.wo[win].diff ~= %s then return false end
            if vim.wo[win].diff and vim.wo[win].foldenable ~= %s then return false end
          end
        end
        return count == %d
      ]]):format(expected[2], tostring(expected[3]), tostring(expected[2] == 'dual'), tostring(expected[3]), expected[2] == 'dual' and 2 or 1)
      if kind == 'project' then
        check = check:gsub('line_log_diff_', 'sidebar_diff_'):gsub(
          'if vim.w%[win%].git_line_log_diff or vim.w%[win%].git_project_log_diff then',
          'local d=require("lu5je0.ext.sidebar.state").diff_preview; if win==d.win_single or win==d.win_left or win==d.win_right then'
        )
      end
      c.wait(check)
    end
    c.stop()
  end)
end

run('closing the line log also closes its single and dual diff windows', function()
  for _, mode in ipairs { 'single', 'dual' } do
    local c = child('line', mode)
    c.go('picked-change')
    c.wait(([[
      local count = 0
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if vim.w[win].git_line_log_diff then count = count + 1 end
      end
      return count == %d
    ]]):format(mode == 'dual' and 2 or 1))
    c.q([[
      _G.line_diff_windows = {}
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if vim.w[win].git_line_log_diff then
          line_diff_windows[win] = vim.api.nvim_win_get_buf(win)
        end
      end
    ]])
    c.feed(':close<CR>')
    c.q([[
      assert(not vim.api.nvim_win_is_valid(log_win))
      for win, buf in pairs(line_diff_windows) do
        assert(not vim.api.nvim_win_is_valid(win), 'a diff window outlived the line log')
        assert(not vim.api.nvim_buf_is_valid(buf), 'a diff buffer outlived the line log')
      end
      local ns = vim.api.nvim_create_namespace('git_line_log_selected')
      assert(#vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {}) == 0)
    ]])
    c.stop()
  end
end)

run('continuous selection: one net patch per path, original marks survive tree expansion', function()
  local index_before = git { 'hash-object', '.git/index' }
  local c = child('project')
  for _, name in ipairs { 'picked-root', 'skipped-middle', 'picked-change' } do
    c.go(name)
    c.feed('<Mark>')
  end
  c.selected(3)
  c.feed('l')
  c.q([[
    assert(#vim.api.nvim_buf_get_extmarks(log_buf,vim.api.nvim_create_namespace('git_commit_selection'),0,-1,{})==3)
  ]])
  c.feed('<Mark>')
  c.selected(2)
  c.feed('<Mark>')
  c.selected(3)
  c.feed('<CR>')
  local tree_text = c.tree_text()
  contains(tree_text, 'Selected 3 commits')
  local _, count = tree_text:gsub('demo%.txt', '')
  assert(count == 1, 'same file must only appear once')
  local text = c.preview()
  contains(text, '+gamma')
  excludes(text, '+alpha')
  excludes(text, '+beta')
  local _, patches = text:gsub('\n@@ ', '')
  assert(patches == 1, 'selected commits should produce one net patch')
  c.feed('d')
  c.dual_ready()
  c.q([[
    local texts={}
    for _,w in ipairs(preview_wins()) do texts[#texts+1]=table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w),0,-1,false),'\n') end
    assert(vim.tbl_contains(texts,''))
    assert(vim.tbl_contains(texts,'gamma\nunselected source line'))
  ]])
  c.feed(']f')
  c.wait([[return preview_status():find('extra.txt',1,true)~=nil]])
  c.feed('[fd')
  c.preview()
  c.pick('中文 name.txt')
  contains(c.preview(), '+unicode filename')
  c.feed('q')
  c.wait([[return #vim.api.nvim_list_tabpages()==1]])
  c.selected(3)
  c.feed('U')
  c.q([[assert(not vim.wo[log_win].statusline:find('selected',1,true))]])
  assert(index_before == git { 'hash-object', '.git/index' }, 'real index changed')
  c.stop()
end)

run('dependent nonadjacent commits report a conflict without altering the index or worktree', function()
  local index_before = git { 'hash-object', '.git/index' }
  local before = table.concat(vim.fn.readfile(repo .. '/renamed.txt'), '\n')
  local c = child('project')
  pick_commits(c, { 'picked-root', 'picked-change' })
  contains(merge_error(c), 'conflict')
  assert(index_before == git { 'hash-object', '.git/index' }, 'real index changed on conflict')
  assert(before == table.concat(vim.fn.readfile(repo .. '/renamed.txt'), '\n'), 'worktree changed on conflict')
  c.feed('q')
  c.wait([[return #vim.api.nvim_list_tabpages()==1]])
  c.stop()
end)

run('nested merged tree folds, expands and automatically previews files', function()
  local c = child('project')
  pick_commits(c, { 'picked-change' })
  contains(c.tree_text(), 'nested/dir')
  c.pick('one.txt')
  contains(c.preview(), '+nested one')
  c.feed('h')
  excludes(c.tree_text(), 'one.txt')
  excludes(c.tree_text(), 'two.txt')
  c.feed('l')
  contains(c.tree_text(), 'two.txt')
  c.pick('two.txt', false)
  contains(c.preview(), '+nested two')
  c.feed('H')
  excludes(c.tree_text(), 'demo.txt')
  c.feed('<CR>')
  contains(c.tree_text(), 'demo.txt')
  c.pick('extra.txt', false)
  contains(c.preview(), '+extra')
  c.feed('d')
  c.dual_ready()
  c.q([[vim.api.nvim_set_current_win(preview_wins()[2])]])
  c.feed('d')
  c.preview()
  contains(c.tree_text(), 'nested/dir')
  c.stop()
end)

run('Visual Enter computes net changes for line, character and block selections', function()
  local c = child('project')
  local top, bottom = c.row('picked-change'), c.row('picked-root')
  for _, mode in ipairs { 'V', 'v', '<C-v>' } do
    c.feed(bottom .. 'G' .. mode .. top .. 'G<CR>')
    contains(c.tree_text(), 'Selected 3 commits')
    local text = c.preview()
    contains(text, '+gamma')
    excludes(text, '+beta')
    excludes(text, '+alpha')
    c.feed('q')
    c.wait([[return #vim.api.nvim_list_tabpages()==1]])
  end
  c.feed(top .. 'GV' .. bottom .. 'G<Mark>')
  c.selected(3)
  c.feed('<Mark>')
  c.q([[assert(not vim.wo[log_win].statusline:find('selected',1,true))]])
  c.stop()
end)

run('History merge groups preview each parent and include manual merge edits', function()
  write('merge-shared.txt', { 'base' })
  write('merge-old.txt', { 'unique rename contents' })
  write('merge-deleted.txt', { 'delete me' })
  commit('merge-fixture-base')
  local main = git { 'branch', '--show-current' }
  git { 'checkout', '-qb', 'history-side' }
  write('merge-shared.txt', { 'side' })
  write('merge-side.txt', { 'side addition' })
  git { 'mv', 'merge-old.txt', '合并 renamed.txt' }
  git { 'rm', 'merge-deleted.txt' }
  local side = commit('history-side-change')
  git { 'checkout', '-q', main }
  write('merge-shared.txt', { 'main' })
  write('merge-main.txt', { 'main addition' })
  local first_parent = commit('history-main-change')
  local merged = vim.system({ 'git', '-C', repo, '-c', 'user.name=Test', '-c', 'user.email=test@example.com', 'merge', '--no-commit', '--no-ff', 'history-side' }, { text = true }):wait()
  assert(merged.code == 1, merged.stderr)
  write('merge-shared.txt', { 'manual merge result' })
  local sha = commit('history-merge-result')
  local c = child('project')
  c.go('history-merge-result')
  c.q([[
    local s=require('lu5je0.ext.sidebar.state')
    for _,commit in ipairs(s.history.commits) do
      assert(not commit.parent_diffs or #commit.parent_diffs==0, 'merge must load only on expansion')
    end
  ]])
  c.feed('zO')
  c.wait([[
    local h=require('lu5je0.ext.sidebar.state').history
    return h.commits[1].parent_diffs and #h.commits[1].parent_diffs==2
      and h.commits[1].parent_diffs[2].loaded
  ]])
  c.q([[
    local first,second=...
    local s=require('lu5je0.ext.sidebar.state')
    local ctx=require('lu5je0.ext.sidebar.lifecycle').capture()
    local history=require('lu5je0.ext.sidebar.sources.history')
    local groups=s.history.commits[1].parent_diffs
    assert(groups[1].hash:find(first,1,true)==1, vim.inspect({groups,first,second}))
    assert(groups[2].hash:find(second,1,true)==1)
    function merge_file_row(index,path)
      for row,item in ipairs(s.history.display_items) do
        if item.type=='file' and item.node.parent_group==groups[index] and item.node.rel_path==path then return row end
      end
      error('missing merge file '..index..' '..path)
    end
    function check_merge_target(index,path,old_path,kind)
      local row=merge_file_row(index,path)
      local targets=history.preview_item(s.history.display_items[row],ctx).diff_targets
      assert(targets.left.kind==(kind=='A' and 'empty' or 'git_show'))
      assert(targets.right.kind==(kind=='D' and 'empty' or 'git_show'))
      if kind~='A' then assert(targets.left.spec==groups[index].hash..':'..(old_path or path)) end
      if kind~='D' then assert(targets.right.spec==s.history.commits[1].hash..':'..path) end
      return row
    end
    check_merge_target(1,'合并 renamed.txt','merge-old.txt','R')
    check_merge_target(1,'merge-deleted.txt',nil,'D')
    check_merge_target(1,'merge-side.txt',nil,'A')
    check_merge_target(2,'merge-main.txt',nil,'A')
    check_merge_target(1,'merge-shared.txt')
    local row=check_merge_target(2,'merge-shared.txt')
    vim.api.nvim_win_set_cursor(s.win,{row,0})
  ]], { first_parent, side })
  c.feed('<Space>')
  c.wait([[
    local s=require('lu5je0.ext.sidebar.state'); local dp=s.diff_preview
    if not dp.win_single or not vim.api.nvim_win_is_valid(dp.win_single) then return false end
    local text=table.concat(vim.api.nvim_buf_get_lines(dp.buf_single,0,-1,false),'\n')
    return text:find('-side',1,true) and text:find('+manual merge result',1,true)
  ]])
  c.q([[require('lu5je0.ext.sidebar.actions.preview').stop()]])
  c.feed('h')
  c.q([[
    local s=require('lu5je0.ext.sidebar.state')
    local line=vim.api.nvim_win_get_cursor(s.win)[1]
    local item=s.history.display_items[line]
    assert(item.type=='parent' and item.node.parent_group.index==2, vim.inspect(item))
    assert(not item.node.parent_group.expanded, 'parent must close')
    assert(s.history.commits[1].parent_diffs[1].expanded)
  ]])
  c.feed('l')
  c.q([[
    local s=require('lu5je0.ext.sidebar.state')
    assert(s.history.commits[1].parent_diffs[2].expanded)
  ]])
  c.feed('zC')
  c.q([[
    local s=require('lu5je0.ext.sidebar.state')
    local item=s.history.display_items[vim.fn.line('.')]
    assert(item.type=='parent' and item.node.parent_group.index==2 and not item.node.parent_group.expanded)
    assert(item.node.commit.expanded)
    assert(item.node.parent_group.expand_dirs==false and item.node.commit.parent_diffs[1].expanded)
  ]])
  c.go('history-merge-result')
  c.feed('zC')
  c.q([[
    local s=require('lu5je0.ext.sidebar.state')
    local item=s.history.display_items[vim.fn.line('.')]
    assert(item.type=='commit' and not item.node.commit.expanded)
    for _,group in ipairs(item.node.commit.parent_diffs) do assert(not group.expanded and group.expand_dirs==false) end
  ]])
  c.feed('zR')
  c.q([[
    local h=require('lu5je0.ext.sidebar.state').history
    assert(h.commits[1].expanded and h.commits[1].parent_diffs[2].expanded)
    assert(not h.commits[2].expanded)
  ]])
  c.q([[
    local sha,repo=...
    for _,win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if win~=require('lu5je0.ext.sidebar.state').win and vim.api.nvim_win_get_config(win).relative=='' then
        vim.api.nvim_set_current_win(win)
        break
      end
    end
    vim.cmd.edit(repo..'/renamed.txt')
    require('lu5je0.ext.sidebar.sources.history').open({jump_to_sha=sha,jump_to_file='合并 renamed.txt'})
  ]], { sha, repo })
  c.wait([[
    local s=require('lu5je0.ext.sidebar.state')
    local line=vim.api.nvim_win_get_cursor(s.win)[1]
    local item=s.history.display_items[line]
    return not s.history.pending_jump_sha and item and item.node.rel_path=='合并 renamed.txt'
  ]])
  c.stop()
end)

run('History yn and yp copy the name and path of the current tree item', function()
  local c = child('project')
  assert(c.q([[return vim.fn['provider#clipboard#Executable']()]]) == 'git-selection-test')
  local function check_copy(row, name, path)
    c.go(row)
    c.feed('yn')
    assert(c.q([[return vim.fn.getreg('"')]]) == name)
    c.feed('yp')
    assert(c.q([[return vim.fn.getreg('"')]]) == repo .. '/' .. path)
    assert(c.q([[return vim.fn.getreg('+')]]) == repo .. '/' .. path)
    assert(c.q([[return vim.fn.getreg('*')]]) == '')
  end
  c.go('picked-change')
  c.feed('l')
  check_copy('nested/dir', 'dir', 'nested/dir')
  check_copy('one.txt', 'one.txt', 'nested/dir/one.txt')
  c.go('picked-delete')
  c.feed('l')
  check_copy('extra.txt', 'extra.txt', 'extra.txt')
  c.go('picked-delete')
  c.feed('ynyp')
  assert(c.q([[return vim.fn.getreg('"')]]) == repo .. '/extra.txt')
  c.stop()
end)

run('History <leader>fe reveals working tree paths and stays on commits and deleted files', function()
  local c = child('project', nil, true)
  c.go('picked-delete')
  c.feed(',fe')
  assert(c.q([[return vim.api.nvim_get_current_line():find('picked-delete', 1, true) ~= nil]]))
  c.feed('l')
  c.go('extra.txt')
  c.feed(',fe')
  assert(c.q([[return vim.api.nvim_get_current_line():find('extra.txt', 1, true) ~= nil]]))
  c.go('picked-change')
  c.feed('l')
  local function reveal(row, path)
    c.go(row)
    c.feed(',fe')
    c.q([[
      local state = require('lu5je0.ext.sidebar.state')
      assert(state.active_tab_idx == require('lu5je0.ext.sidebar.tabs').index_of('files'))
      assert(state.files.display_items[vim.fn.line('.')].node.abs_path == ...)
    ]], { repo .. '/' .. path })
  end
  reveal('nested/dir', 'nested/dir')
  c.feed(',gl')
  reveal('one.txt', 'nested/dir/one.txt')
  c.stop()
end)

run('History file keys open the selected file log and locate its source in Files', function()
  local c = child('project', nil, true)
  c.go('picked-change')
  c.feed('l')
  c.go('one.txt')
  c.feed('yP')
  assert(c.q([[return vim.fn.getreg('"')]]) == 'nested/dir/one.txt')
  c.feed(',gL')
  c.wait([[return vim.bo.filetype == 'git' and vim.api.nvim_get_current_line():find('picked-change', 1, true) ~= nil]])
  c.feed(',fe')
  c.q([[
    local s = require('lu5je0.ext.sidebar.state')
    assert(vim.api.nvim_get_current_win() == s.win)
    assert(s.files.display_items[vim.fn.line('.')].node.abs_path == ...)
  ]], { repo .. '/nested/dir/one.txt' })
  c.stop()
end)

run('Selected Diff file keys use the merged directory and file paths', function()
  local c = child('project', nil, true)
  pick_commits(c, { 'picked-change' })
  contains(c.tree_text(), 'nested/dir')
  c.pick('nested/dir', false)
  c.feed('yp')
  assert(c.q([[return vim.fn.getreg('"')]]) == repo .. '/nested/dir')
  c.pick('two.txt', false)
  c.feed(',fe')
  c.q([[
    local s = require('lu5je0.ext.sidebar.state')
    assert(vim.api.nvim_win_is_valid(tree_win()))
    assert(s.files.display_items[vim.fn.line('.')].node.abs_path == ...)
  ]], { repo .. '/nested/dir/two.txt' })
  c.stop()
end)

run('History diff file keys follow the current preview across layout switches', function()
  local c = child('project', nil, true)
  c.go('picked-change')
  c.feed('l')
  c.go('one.txt')
  c.feed(',<Space>')
  c.wait([[return require('lu5je0.ext.sidebar.state').diff_preview.win_single ~= nil]])
  c.go('two.txt')
  c.feed('<Space><Space>')
  c.wait([[return vim.api.nvim_get_current_win() == require('lu5je0.ext.sidebar.state').diff_preview.win_single]])
  c.feed('d')
  c.wait([[return vim.api.nvim_get_current_win() == require('lu5je0.ext.sidebar.state').diff_preview.win_left]])
  c.feed(',fe')
  c.q([[
    local s = require('lu5je0.ext.sidebar.state')
    assert(vim.api.nvim_get_current_win() == s.win and not s.diff_preview.win_left)
    assert(s.files.display_items[vim.fn.line('.')].node.abs_path == ...)
  ]], { repo .. '/nested/dir/two.txt' })
  c.stop()
end)

run('History zC closes the commit and its directories recursively', function()
  local c = child('project')
  c.go('picked-change')
  c.feed('zo')
  c.go('one.txt')
  c.feed('zozO')
  c.q([[assert(vim.api.nvim_get_current_line():find('one.txt',1,true))]])
  c.feed('zC')
  c.q([[
    local h=require('lu5je0.ext.sidebar.state').history
    local item=h.display_items[vim.fn.line('.')]
    assert(item.node.name=='nested' and not item.node.expanded)
    assert(item.parent.type=='commit' and item.parent.node.expanded)
  ]])
  c.go('picked-change')
  c.feed('zC')
  c.q([[
    local h=require('lu5je0.ext.sidebar.state').history
    local item=h.display_items[vim.fn.line('.')]
    assert(item.type=='commit' and item.node.commit.message=='picked-change' and not item.node.commit.expanded)
  ]])
  c.feed('zo')
  c.q([[
    local h=require('lu5je0.ext.sidebar.state').history
    assert(h.display_items[vim.fn.line('.')+1].node.name=='nested')
    assert(not h.display_items[vim.fn.line('.')+1].node.expanded)
  ]])
  excludes(c.q("return table.concat(vim.api.nvim_buf_get_lines(0,0,-1,false),'\\n')"), 'one.txt')
  c.feed('zO')
  c.go('one.txt')
  c.feed('zM')
  c.q([[
    local h=require('lu5je0.ext.sidebar.state').history
    for _,commit in ipairs(h.commits) do assert(not commit.expanded) end
    assert(h.display_items[vim.fn.line('.')].node.commit.message=='picked-change')
  ]])
  c.stop()
end)

run('History merge loading cancels on page leave and resumes all parents with empty groups', function()
  local parents = git { 'rev-parse', 'HEAD', 'HEAD^', 'HEAD^^' }
  local hashes = vim.split(parents, '\n', { trimempty = true })
  local sha = git { '-c', 'user.name=Test', '-c', 'user.email=test@example.com', 'commit-tree', 'HEAD^{tree}', '-p', hashes[1], '-p', hashes[2], '-p', hashes[3], '-m', 'three-parent-fixture' }
  local c = child('project')
  c.q([[
    local sha,parents=...
    local s=require('lu5je0.ext.sidebar.state')
    _G.merge_fixture={hash=sha,short_hash=sha:sub(1,7),parents=parents,message='three-parent-fixture',author='Test',date='2026-01-01',files={},expanded_dirs={}}
    table.insert(s.history.commits,1,merge_fixture)
    require('lu5je0.ext.sidebar.sources.history').render()
    _G.original_system=vim.system
    _G.merge_killed=false
    vim.system=function(args,opts,callback)
      assert(args[3]=='diff',vim.inspect(args))
      _G.late_merge_callback=callback
      return {kill=function() merge_killed=true end}
    end
  ]], { sha, table.concat(hashes, ' ') })
  c.go('three-parent-fixture')
  c.feed('l')
  c.q([[
    local tabs=require('lu5je0.ext.sidebar.tabs')
    tabs.switch_to(require('lu5je0.ext.sidebar.tabs').index_of('files'))
    assert(merge_killed)
    vim.system=original_system
    late_merge_callback({code=0,stdout='M\0stale.txt\0'})
  ]])
  c.q([[
    assert(not merge_fixture.parent_diffs[1].loaded, 'canceled callback must not publish changes')
    assert(#merge_fixture.parent_diffs[1].files==0)
    require('lu5je0.ext.sidebar.tabs').switch_to(require('lu5je0.ext.sidebar.tabs').index_of('history'))
  ]])
  c.wait([[return merge_fixture.parent_diffs[3].loaded]])
  c.q([[
    local source=require('lu5je0.ext.sidebar.sources.history')
    local s=require('lu5je0.ext.sidebar.state')
    assert(#merge_fixture.parent_diffs==3)
    assert(#merge_fixture.parent_diffs[1].files==0)
    local roots=source._spec.build(s.history)
    assert(roots[1].children[1].children[1].name=='No changes')
    assert(not next(s.history.merge_jobs))
    local parent_hl=false
    for _,node in ipairs(roots[1].children) do
      assert(source._spec.render_opts().node_hl(node)=='SidebarHistoryParent')
      parent_hl=true
    end
    assert(parent_hl)
    vim.system=function() error('cached merge must not query Git again') end
  ]])
  c.go('three-parent-fixture')
  c.feed('hl')
  c.q([[vim.system=original_system]])
  c.stop()
end)

run('merge selection compares its first parent', function()
  local main = git { 'branch', '--show-current' }
  git { 'checkout', '-qb', 'selection-side' }
  write('side.txt', { 'from side' })
  commit('side-change')
  git { 'checkout', '-q', main }
  write('main.txt', { 'already on first parent' })
  commit('main-change')
  git { '-c', 'user.name=Test', '-c', 'user.email=test@example.com', 'merge', '-q', '--no-ff', 'selection-side', '-m', 'picked-merge' }
  local c = child('project')
  pick_commits(c, { 'picked-merge' })
  contains(c.tree_text(), 'side.txt')
  excludes(c.tree_text(), 'main.txt')
  contains(c.preview(), '+from side')
  c.stop()
end)

run('independent nonadjacent patches merge without including skipped edits', function()
  local lines = {}
  for i = 1, 16 do
    lines[i] = 'base-' .. i
  end
  write('gap.txt', lines)
  commit('gap-base')
  lines[1] = 'selected-first'
  write('gap.txt', lines)
  commit('gap-picked-a')
  lines[16] = 'skipped-last'
  write('gap.txt', lines)
  write('skipped.txt', { 'must not leak' })
  commit('gap-skipped')
  lines[8] = 'selected-middle'
  write('gap.txt', lines)
  commit('gap-picked-c')
  local index_before = git { 'hash-object', '.git/index' }
  local c = child('project')
  pick_commits(c, { 'gap-picked-a', 'gap-picked-c' })
  local tree_text = c.tree_text()
  contains(tree_text, 'gap.txt')
  excludes(tree_text, 'skipped.txt')
  local text = c.preview()
  contains(text, '+selected-first')
  contains(text, '+selected-middle')
  excludes(text, 'skipped-last')
  contains(text, 'base-16')
  c.feed('d')
  c.dual_ready()
  c.q([[
    for _,w in ipairs(preview_wins()) do
      assert(not table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w),0,-1,false),'\n'):find('skipped-last',1,true))
    end
  ]])
  c.feed('c')
  c.dual_ready()
  c.q([[
    for _, win in ipairs(preview_wins()) do assert(vim.wo[win].foldenable) end
  ]])
  c.feed('d')
  local compact = c.preview()
  contains(compact, '+selected-first')
  contains(compact, '+selected-middle')
  excludes(compact, 'base-16')
  c.feed('c')
  contains(c.preview(), 'base-16')
  c.feed('d')
  c.dual_ready()
  c.q([[
    for _, win in ipairs(preview_wins()) do assert(not vim.wo[win].foldenable) end
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      for _, map in ipairs(vim.api.nvim_buf_get_keymap(vim.api.nvim_win_get_buf(win), 'n')) do
        assert(map.lhs ~= 'D', 'D must not have a buffer mapping')
      end
    end
  ]])
  assert(index_before == git { 'hash-object', '.git/index' }, 'real index changed after clean merge')
  c.stop()
end)

run('reverted content and add-then-delete disappear from the net tree', function()
  write('cancel.txt', { 'original' })
  commit('cancel-base')
  write('cancel.txt', { 'temporary' })
  write('ephemeral.txt', { 'temporary' })
  commit('cancel-picked-a')
  write('cancel.txt', { 'original' })
  git { 'rm', 'ephemeral.txt' }
  write('retained.txt', { 'retained' })
  commit('cancel-picked-b')
  local c = child('project')
  pick_commits(c, { 'cancel-picked-a', 'cancel-picked-b' })
  local text = c.tree_text()
  excludes(text, 'cancel.txt')
  excludes(text, 'ephemeral.txt')
  contains(text, 'retained.txt')
  contains(c.preview(), '+retained')
  c.stop()
end)

run('all-cancelled selections show no net changes and no partial preview', function()
  write('cancel.txt', { 'again' })
  commit('empty-picked-a')
  write('cancel.txt', { 'original' })
  commit('empty-picked-b')
  local c = child('project')
  pick_commits(c, { 'empty-picked-a', 'empty-picked-b' })
  contains(c.tree_text(), 'No net changes')
  c.q([[assert(#preview_wins()==0)]])
  c.feed('q')
  c.wait([[return #vim.api.nvim_list_tabpages()==1]])
  c.stop()
end)

run('History excludes local changes while Changes previews untracked files', function()
  write('untracked.txt', { 'local new file' })
  local c = child('project')
  -- Each file changes once across these selections, so all patches apply cleanly.
  pick_commits(c, { 'picked-rename', 'picked-delete' })
  contains(c.tree_text(), 'renamed.txt')
  excludes(c.tree_text(), 'local new file')
  c.pick('renamed.txt')
  contains(c.preview(), 'rename from demo.txt')
  c.pick('extra.txt')
  contains(c.preview(), '-extra')
  c.feed('q')
  c.wait([[return #vim.api.nvim_list_tabpages()==1]])
  c.q([[
    for _,entry in ipairs(require('lu5je0.ext.sidebar.state').history.commits) do
      assert(not entry.local_change and entry.hash~='local-change')
    end
    assert(not table.concat(vim.api.nvim_buf_get_lines(log_buf,0,-1,false),'\n'):find('Local changes',1,true))
  ]])
  c.q([[vim.cmd.cd(...)]], { repo })
  c.feed(',gs')
  c.wait([[return table.concat(vim.api.nvim_buf_get_lines(log_buf,0,-1,false),'\n'):find('untracked.txt',1,true)~=nil]])
  c.go('untracked.txt')
  c.feed('<Space>')
  c.wait([[local d=require('lu5je0.ext.sidebar.state').diff_preview; return d.win_single~=nil]])
  c.q([[
    local d=require('lu5je0.ext.sidebar.state').diff_preview
    assert(table.concat(vim.api.nvim_buf_get_lines(d.buf_single,0,-1,false),'\n'):find('+local new file',1,true))
  ]])
  c.stop()
  vim.fn.delete(repo .. '/untracked.txt')
end)

run('line history merges selected blocks, filters cancellation and reports skipped dependencies', function()
  local c = child('line')
  pick_commits(c, { 'picked-root', 'skipped-middle', 'picked-change' })
  local text = c.preview()
  contains(text, '+gamma')
  excludes(text, '+beta')
  excludes(text, 'unselected source line')
  c.feed('d')
  c.dual_ready()
  c.q([[
    local texts={}
    for _,w in ipairs(preview_wins()) do texts[#texts+1]=table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w),0,-1,false),'\n') end
    assert(vim.tbl_contains(texts,'gamma'))
  ]])
  c.feed('q')
  c.wait([[return #vim.api.nvim_list_tabpages()==1]])
  c.feed('U')
  pick_commits(c, { 'picked-root', 'picked-change' })
  contains(merge_error(c), 'conflict')
  c.stop()
end)

run('tracked blocks three-way merge independent gaps and filter complete cancellation', function()
  local c = child('line')
  c.q([[
    local Block=require('lu5je0.ext.git.line-log.block')
    local base={}
    for i=1,16 do base[i]='base-'..i end
    local a=vim.deepcopy(base);a[1]='selected-first'
    local b=vim.deepcopy(a);b[16]='skipped-last'
    local last=vim.deepcopy(b);last[8]='selected-middle'
    local options=require('lu5je0.ext.git.common.net-diff').blocks({
      {hash='a',old_path='block.txt',path='block.txt',old_block=Block.new(base,1,16),new_block=Block.new(a,1,16)},
      {hash='c',old_path='block.txt',path='block.txt',old_block=Block.new(b,1,16),new_block=Block.new(last,1,16)},
    })
    require('lu5je0.ext.git.common.selected-diff').open(options)
  ]])
  local text = c.preview()
  contains(text, '+selected-first')
  contains(text, '+selected-middle')
  excludes(text, 'skipped-last')
  c.feed('q')
  c.wait([[return #vim.api.nvim_list_tabpages()==1]])
  c.q([[
    local Block=require('lu5je0.ext.git.line-log.block')
    local a=Block.new({'original'},1,1)
    local b=Block.new({'temporary'},1,1)
    require('lu5je0.ext.git.common.selected-diff').open(require('lu5je0.ext.git.common.net-diff').blocks({
      {hash='a',old_path='block.txt',path='block.txt',old_block=a,new_block=b},
      {hash='b',old_path='block.txt',path='block.txt',old_block=b,new_block=a},
    }))
  ]])
  contains(c.tree_text(), 'No net changes')
  c.q([[assert(#preview_wins()==0)]])
  c.stop()
end)

run('History hosts the project tree, isolates page mappings and restores selection', function()
  local c = child('project')
  c.q([[
    local s = require('lu5je0.ext.sidebar.state')
    assert(s.win == log_win and s.buf == log_buf)
    assert(s.active_tab_idx == require('lu5je0.ext.sidebar.tabs').index_of('history'))
    assert(vim.bo[log_buf].filetype == 'Sidebar')
    assert(vim.api.nvim_win_get_height(log_win) == vim.api.nvim_win_get_height(1000))
    assert(vim.api.nvim_win_get_width(log_win) == 50)
    assert(vim.fn.maparg('dd', 'n') == '')
  ]])
  c.go('picked-rename')
  c.feed('<Mark>l')
  c.go('renamed.txt')
  c.feed('<Space>')
  c.wait([[local d=require('lu5je0.ext.sidebar.state').diff_preview; return d.win_single ~= nil and vim.api.nvim_win_is_valid(d.win_single)]])
  c.q([[
    local s = require('lu5je0.ext.sidebar.state')
    local h = s.history
    assert(vim.api.nvim_win_get_width(s.win) == 50)
    assert(vim.wo[s.win].winfixbuf)
    assert(vim.api.nvim_win_get_config(s.diff_preview.win_single).relative == 'editor')
    assert(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(1000)):find('renamed.txt',1,true))
    require('lu5je0.ext.sidebar.actions.diff_preview').toggle_mode()
    require('lu5je0.ext.sidebar.actions.preview').refresh()
    require('lu5je0.ext.sidebar.tabs').switch_to(require('lu5je0.ext.sidebar.tabs').index_of('buffers'))
    assert(s.diff_preview.win_single == nil and s.diff_preview.win_left == nil)
    assert(vim.fn.maparg('d','n') == '')
    _G.buffers_text = vim.api.nvim_buf_get_lines(s.buf,0,-1,false)
  ]])
  vim.wait(200, function()
    return false
  end)
  c.q([[
    local s = require('lu5je0.ext.sidebar.state')
    assert(vim.deep_equal(buffers_text,vim.api.nvim_buf_get_lines(s.buf,0,-1,false)))
    assert(#vim.api.nvim_buf_get_extmarks(s.buf,vim.api.nvim_create_namespace('git_commit_selection'),0,-1,{})==0)
    require('lu5je0.ext.sidebar.tabs').switch_to(require('lu5je0.ext.sidebar.tabs').index_of('history'))
    assert(vim.tbl_count(s.history.selected_commits)==1)
    assert(#vim.api.nvim_buf_get_extmarks(s.buf,vim.api.nvim_create_namespace('git_commit_selection'),0,-1,{})==1)
  ]])
  c.go('picked-rename')
  c.q([[_G.history_cursor = vim.api.nvim_win_get_cursor(log_win)]])
  c.feed(',e')
  c.wait([[return not require('lu5je0.ext.sidebar.state'):is_open()]])
  c.feed(',e')
  c.wait([[return require('lu5je0.ext.sidebar.state'):is_open()]])
  c.q([[
    local s = require('lu5je0.ext.sidebar.state')
    assert(s.active_tab_idx == require('lu5je0.ext.sidebar.tabs').index_of('history'))
    assert(vim.deep_equal(vim.api.nvim_win_get_cursor(s.win), history_cursor))
    assert(vim.tbl_count(s.history.selected_commits)==1)
    assert(vim.api.nvim_get_current_win() == 1000)
    vim.api.nvim_set_current_win(s.win)
  ]])
  c.feed('q')
  c.q([[assert(not require('lu5je0.ext.sidebar.state'):is_open())]])
  c.feed(',gl')
  c.wait([[return require('lu5je0.ext.sidebar.state'):is_open()]])
  c.q([[assert(vim.tbl_count(require('lu5je0.ext.sidebar.state').history.selected_commits)==1)]])
  c.stop()
end)

run('History graph toggle preserves cursor selection and uses disjoint highlight spans', function()
  local c = child('project')
  c.go('picked-change')
  c.feed('m')
  c.q([[
    local state=require('lu5je0.ext.sidebar.state')
    _G.graph_cursor=vim.api.nvim_win_get_cursor(state.win)
    _G.initial_lines=vim.api.nvim_buf_get_lines(state.buf,0,-1,false)
    function check_history_highlights()
      local source=require('lu5je0.ext.sidebar.sources.history')
      local spec=source._spec
      local lines,items,hls,vt=require('lu5je0.ext.sidebar.render').render_tree(spec.build(state.history),spec.render_opts())
      spec.decorate(state.history,lines,items,hls,vt)
      local groups={}
      for _,hl in ipairs(hls) do
        if hl.col_start<hl.col_end then
          local ranges=groups[hl.line] or {}; groups[hl.line]=ranges
          for _,previous in ipairs(ranges) do
            assert(hl.col_end<=previous.col_start or hl.col_start>=previous.col_end, 'overlapping colors: '..hl.hl..' / '..previous.hl)
          end
          ranges[#ranges+1]=hl
        end
      end
    end
    check_history_highlights()
  ]])
  c.feed('gG')
  c.q([[
    local s=require('lu5je0.ext.sidebar.state')
    assert(s.history.graph_enabled and #s.history.graph_rows==#s.history.commits)
    assert(vim.deep_equal(graph_cursor,vim.api.nvim_win_get_cursor(s.win)))
    assert(vim.tbl_count(s.history.selected_commits)==1)
    local lines=vim.api.nvim_buf_get_lines(s.buf,0,-1,false)
    for i,row in ipairs(s.history.graph_rows) do
      if row.width==1 then
        local hash=s.history.commits[i].short_hash
        local before=initial_lines[i]:find(hash,1,true)
        local after=lines[i]:find(hash,1,true)
        assert(vim.fn.strdisplaywidth(initial_lines[i]:sub(1,before-1))==vim.fn.strdisplaywidth(lines[i]:sub(1,after-1)), 'gG must not shift the single-lane hash column')
      end
    end
    _G.cached_graph=s.history.graph_rows
    check_history_highlights()
  ]])
  c.feed('gG')
  c.q([[
    local s=require('lu5je0.ext.sidebar.state')
    assert(not s.history.graph_enabled)
    assert(vim.deep_equal(initial_lines,vim.api.nvim_buf_get_lines(s.buf,0,-1,false)))
    check_history_highlights()
  ]])
  c.feed('gG')
  c.q([[assert(require('lu5je0.ext.sidebar.state').history.graph_rows==cached_graph)]])
  c.feed('U')
  c.feed('l')
  c.go('demo.txt')
  c.feed('<Space>')
  c.wait([[return require('lu5je0.ext.sidebar.state').diff_preview.win_single~=nil]])
  c.feed('<Esc>q,gl')
  c.q([[assert(require('lu5je0.ext.sidebar.state').history.graph_enabled)]])
  c.stop()
end)

run('History commits and Changes sections keep cursor on l while directories enter children', function()
  write('cursor-dir/child.txt', { 'untracked' })
  local c = child('project')
  c.go('picked-change')
  c.q([=[_G.saved_row=vim.api.nvim_win_get_cursor(log_win)[1]]=])
  c.feed('l')
  c.q([=[
    local s=require('lu5je0.ext.sidebar.state')
    assert(vim.api.nvim_win_get_cursor(s.win)[1]==saved_row)
    assert(s.history.display_items[saved_row].node.commit.expanded)
  ]=])
  c.feed('l')
  c.q([=[assert(vim.api.nvim_win_get_cursor(log_win)[1]==saved_row, 'l on an expanded commit must stay put')]=])
  c.go('nested/dir')
  c.feed('h')
  c.feed('l')
  c.q([=[assert(vim.api.nvim_get_current_line():find('one.txt',1,true), 'directory l must still enter its first child')]=])
  c.q([=[vim.cmd.cd(...)]=], { repo })
  c.feed(',gs')
  c.wait([=[return table.concat(vim.api.nvim_buf_get_lines(log_buf,0,-1,false),'\n'):find('cursor-dir',1,true)~=nil]=])
  c.feed('ggh')
  c.feed('l')
  c.q([=[
    local s=require('lu5je0.ext.sidebar.state')
    assert(vim.api.nvim_win_get_cursor(s.win)[1]==1)
    assert(s.git_changes.display_items[1]._is_section and s.git_changes.display_items[1].node.expanded)
  ]=])
  c.feed('l')
  c.q([=[assert(vim.api.nvim_win_get_cursor(log_win)[1]==1)]=])
  c.go('cursor-dir')
  c.feed('hl')
  c.q([=[assert(vim.api.nvim_get_current_line():find('child.txt',1,true), 'Changes directory l must still enter its first child')]=])
  c.stop()
  vim.fn.delete(repo .. '/cursor-dir', 'rf')
end)

run('History navigation respects typed key order and closes the actual parent', function()
  local c = child('project')
  c.feed('ggjl')
  c.q([[
    local h=require('lu5je0.ext.sidebar.state').history
    assert(not h.commits[1].expanded, 'j/l must not expand the previous commit')
    assert(h.commits[2].expanded, 'j/l must expand the second commit')
  ]])
  c.go('picked-change')
  c.feed('l')
  c.go('demo.txt')
  c.feed('h')
  c.q([[
    local s=require('lu5je0.ext.sidebar.state')
    local line=vim.api.nvim_win_get_cursor(s.win)[1]
    local item=s.history.display_items[line]
    assert(item.type=='commit' and item.node.commit.message=='picked-change')
    assert(not item.node.commit.expanded, 'h must close the owning commit, not an unrelated directory')
  ]])
  c.feed('h')
  c.q([[
    local h=require('lu5je0.ext.sidebar.state').history
    assert(h.commits[2].expanded, 'h on a folded commit must not close a preceding commit')
  ]])
  c.stop()
end)

run('History folds after ga rewrite only the affected commit rows', function()
  local c = child('project')
  c.q([[require('lu5je0.ext.git').setup({ project_log = { max_commits = 2 } })]])
  c.feed('r')
  c.wait([[local h=require('lu5je0.ext.sidebar.state').history; return h.limited and #h.commits==2]])
  c.feed('ga')
  c.wait([[local h=require('lu5je0.ext.sidebar.state').history; return h.loaded and #h.commits>2]])
  c.go('skipped-middle')
  c.feed('m')
  c.go('picked-change')
  c.q([[
    local s=require('lu5je0.ext.sidebar.state')
    _G.fold_row=vim.api.nvim_win_get_cursor(s.win)[1]
    _G.fold_updates={}
    _G.sidebar_ns=require('lu5je0.ext.sidebar.view').ns_id()
    for _,mark in ipairs(vim.api.nvim_buf_get_extmarks(s.buf,sidebar_ns,0,-1,{details=true})) do
      if mark[2]==fold_row and mark[4].virt_text then
        _G.next_date=mark[1]
        break
      end
    end
    assert(next_date, 'the next commit should have a date extmark')
    vim.api.nvim_buf_attach(s.buf,false,{on_lines=function(_,_,_,first,last,new_last)
      fold_updates[#fold_updates+1]={first,last,new_last}
    end})
  ]])
  c.feed('l')
  c.q([[
    local s=require('lu5je0.ext.sidebar.state')
    local first,last,new_last=unpack(fold_updates[1])
    assert(first==fold_row-1 and last==fold_row and new_last>last, vim.inspect(fold_updates))
    assert(vim.api.nvim_buf_get_extmark_by_id(s.buf,sidebar_ns,next_date,{})[1]==new_last)
  ]])
  c.feed('h')
  c.q([[
    local s=require('lu5je0.ext.sidebar.state')
    assert(#fold_updates==2, vim.inspect(fold_updates))
    assert(vim.deep_equal(fold_updates[2],{fold_row-1,fold_updates[1][3],fold_row}), vim.inspect(fold_updates))
    assert(vim.api.nvim_buf_get_extmark_by_id(s.buf,sidebar_ns,next_date,{})[1]==fold_row)
    for row,item in ipairs(s.history.display_items) do
      assert(item.line_idx==row-1)
    end
    local ns=vim.api.nvim_create_namespace('git_commit_selection')
    local marks=vim.api.nvim_buf_get_extmarks(s.buf,ns,0,-1,{})
    assert(#marks==1 and s.history.display_items[marks[1][2]+1].node.commit.message=='skipped-middle')
  ]])
  c.stop()
end)

run('History ga preserves the cursor and viewport during and after loading', function()
  write('ga-cursor/sub/first.txt', { 'first' })
  write('ga-cursor/sub/second.txt', { 'second' })
  commit('ga-cursor-files')
  local c = child('project')
  c.q([[require('lu5je0.ext.git').setup({ project_log = { max_commits = 2 } })]])
  c.feed('r')
  c.wait([[local h=require('lu5je0.ext.sidebar.state').history; return h.limited and #h.commits==2]])
  c.go('ga-cursor-files')
  c.feed('ml')
  c.go('first.txt')
  c.q([[
    local system=vim.system
    vim.system=function(args,opts,callback)
      if args[1]=='git' and args[2]=='log' then
        _G.finish_ga=function()
          vim.system=system
          system(args,opts,callback)
        end
        return {kill=function() end}
      end
      return system(args,opts,callback)
    end
    _G.before_ga=vim.fn.winsaveview()
  ]])
  c.feed('ga')
  c.q([[
    local h=require('lu5je0.ext.sidebar.state').history
    assert(h.loading and #h.commits==2)
    assert(vim.deep_equal(vim.fn.winsaveview(),before_ga))
  ]])
  c.go('second.txt')
  c.q([[
    vim.wo.scrolloff=0
    vim.fn.winrestview({topline=2})
    _G.during_ga=vim.fn.winsaveview()
    assert(during_ga.topline==2)
    finish_ga()
  ]])
  c.wait([[local h=require('lu5je0.ext.sidebar.state').history; return h.loaded and not h.loading and #h.commits>2]])
  c.q([[
    local h=require('lu5je0.ext.sidebar.state').history
    assert(vim.deep_equal(vim.fn.winsaveview(),during_ga))
    assert(h.display_items[during_ga.lnum].node.rel_path=='ga-cursor/sub/second.txt')
    assert(vim.tbl_count(h.selected_commits)==1)
  ]])
  c.stop()
end)

run('History preserves child folds when reopening parents and reveals jump targets', function()
  write('fold-parent/child/one.txt', { 'one' })
  write('fold-parent/sibling.txt', { 'sibling' })
  local fold_commit = commit('fold-state')
  local c = child('project')
  c.go('fold-state')
  c.feed('l')
  c.go('one.txt')
  -- Fold the leaf directory and then its parent, retaining both fold flags.
  c.feed('hh')
  c.feed('l')
  c.q([=[
    local s=require('lu5je0.ext.sidebar.state')
    local item=s.history.display_items[vim.api.nvim_win_get_cursor(s.win)[1]]
    assert(item.node.name=='child' and not item.node.expanded, 'reopening a parent must preserve its folded child')
    for _,child in ipairs(s.history.display_items) do
      assert(child.node.name~='one.txt', 'files under the folded child must remain hidden')
    end
  ]=])
  c.feed('hh')
  c.feed('<CR>')
  c.go('fold-parent')
  c.q([=[
    local s=require('lu5je0.ext.sidebar.state')
    local item=s.history.display_items[vim.api.nvim_win_get_cursor(s.win)[1]]
    assert(not item.node.expanded, 'reopening a commit must preserve its folded directories')
  ]=])
  c.feed('l')
  c.q([=[
    local s=require('lu5je0.ext.sidebar.state')
    local item=s.history.display_items[vim.api.nvim_win_get_cursor(s.win)[1]]
    assert(item.node.name=='child' and not item.node.expanded, 'nested fold state must survive closing the commit')
  ]=])
  c.feed('l')
  c.go('one.txt')
  c.q([=[require('lu5je0.ext.sidebar.sources.history').open({jump_to_sha=...,jump_to_file='fold-parent/child/one.txt'})]=], { fold_commit })
  c.wait([=[
    local s=require('lu5je0.ext.sidebar.state')
    local item=s.history.display_items[vim.api.nvim_win_get_cursor(s.win)[1]]
    return item and item.node.rel_path=='fold-parent/child/one.txt'
  ]=])
  c.stop()
end)

run('History opens and closes a whole single-directory chain and stops at branches', function()
  write('chain/a/b/leaf/one.txt', { 'one' })
  write('chain/a/b/peer.txt', { 'peer' })
  commit('single-directory-chain')
  local c = child('project')
  c.go('single-directory-chain')
  c.feed('l')
  c.go('one.txt')
  c.feed('hh')
  c.q([=[
    local s=require('lu5je0.ext.sidebar.state')
    local item=s.history.display_items[vim.api.nvim_win_get_cursor(s.win)[1]]
    assert(item.node.name=='chain' and not item.node.expanded, 'h must collapse the whole displayed parent chain')
  ]=])
  c.feed('l')
  c.q([=[
    local s=require('lu5je0.ext.sidebar.state')
    local item=s.history.display_items[vim.api.nvim_win_get_cursor(s.win)[1]]
    assert(item.node.name=='leaf' and not item.node.expanded, 'auto expansion must stop at b with two children')
    local text=table.concat(vim.api.nvim_buf_get_lines(s.buf,0,-1,false),'\n')
    assert(text:find('chain/a/b',1,true), 'the directory chain must be expanded and compressed in one action')
    assert(not text:find('one.txt',1,true), 'folded descendants beyond the branch must stay folded')
  ]=])
  c.go('peer.txt')
  c.feed('h')
  c.q([=[
    local s=require('lu5je0.ext.sidebar.state')
    local item=s.history.display_items[vim.api.nvim_win_get_cursor(s.win)[1]]
    assert(item.node.name=='chain' and not item.node.expanded, 'h from a direct file must collapse the whole chain')
  ]=])
  c.feed('l')
  c.go('chain/a/b')
  c.feed('zc')
  c.q([=[
    local s=require('lu5je0.ext.sidebar.state')
    local item=s.history.display_items[vim.api.nvim_win_get_cursor(s.win)[1]]
    assert(item.node.name=='chain' and not item.node.expanded, 'zc on the compressed row must collapse the whole chain')
  ]=])
  c.stop()
end)

run('Space previews close on row changes, Leader-Space follows, and both close on window changes', function()
  write('preview.txt', { 'preview contents' })
  write('preview-other.txt', { 'different contents' })
  local c = child('project', 'single', true)
  for _, source in ipairs { 'files', 'git_changes' } do
    c.q([[
      local name = ...
      local s = require('lu5je0.ext.sidebar.state')
      require('lu5je0.ext.sidebar').open_tab(require('lu5je0.ext.sidebar.tabs').index_of(name), { no_toggle = true })
      function preview_win()
        if name == 'git_changes' then return s.diff_preview.win_single end
        local popup = require('lu5je0.core.ui').current_popup
        return popup and popup.winid
      end
      _G.edit_win = require('lu5je0.ext.sidebar.window').get_target_win()
    ]], { source })
    c.wait([[return table.concat(vim.api.nvim_buf_get_lines(log_buf, 0, -1, false), '\n'):find('preview.txt', 1, true) ~= nil]])
    c.go('preview.txt')
    c.feed('<Space>$')
    c.q([[
      local s = require('lu5je0.ext.sidebar.state')
      assert(s.preview.active and vim.api.nvim_win_is_valid(preview_win()))
      _G.original_preview = preview_win()
    ]])
    c.feed('gg')
    c.q([[assert(not vim.api.nvim_win_is_valid(original_preview))]])
    c.go('preview.txt')
    c.feed('<Space>')
    c.q([[original_preview = preview_win(); vim.api.nvim_set_current_win(edit_win)]])
    c.wait([[return not vim.api.nvim_win_is_valid(original_preview)]])
    c.q([[vim.api.nvim_set_current_win(log_win)]])
    c.feed('<Space><Space>')
    c.q([[
      original_preview = preview_win()
      assert(vim.api.nvim_get_current_win() == original_preview, 'double Space must enter the preview')
      assert(not require('lu5je0.ext.sidebar.state').preview.follow)
    ]])
    c.feed('q')
    c.q([[
      assert(not vim.api.nvim_win_is_valid(original_preview))
      assert(vim.api.nvim_get_current_win() == log_win, 'q must return to Sidebar')
    ]])
    c.feed(source == 'files' and '<Space>,<Space>' or ',<Space>')
    c.q([[
      original_preview = preview_win()
      assert(require('lu5je0.ext.sidebar.state').preview.follow)
    ]])
    c.go('preview-other.txt')
    c.wait([[
      local win = preview_win()
      return win == original_preview
        and table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false), '\n')
          :find('different contents', 1, true) ~= nil
    ]])
    c.q([[
      vim.api.nvim_set_current_win(edit_win)
    ]])
    c.wait([[return not vim.api.nvim_win_is_valid(original_preview)]])
  end
  c.stop()
  vim.fn.delete(repo .. '/preview.txt')
  vim.fn.delete(repo .. '/preview-other.txt')
end)

run('History commit Space previews details and follows Sidebar lifecycle', function()
  local c = child('project')
  c.go('picked-rename')
  c.feed('<Space>')
  c.q([=[
    local s=require('lu5je0.ext.sidebar.state')
    local p=s.preview
    assert(p.type=='text' and p.active and vim.api.nvim_win_is_valid(p.text_win))
    assert(vim.api.nvim_get_current_win()==s.win, 'first Space must keep focus in Sidebar')
    local text=table.concat(vim.api.nvim_buf_get_lines(p.text_buf,0,-1,false),'\n')
    for _,expected in ipairs {'commit ', 'Author: Test', 'Date:', 'picked-rename', 'demo.txt → renamed.txt'} do
      assert(text:find(expected,1,true), 'missing commit detail: '..expected)
    end
    assert(vim.tbl_count(s.history.selected_commits)==0)
    assert(not s.history.display_items[vim.api.nvim_win_get_cursor(s.win)[1]].node.commit.expanded)
  ]=])
  c.q([[original_preview = require('lu5je0.ext.sidebar.state').preview.text_win]])
  c.feed(',<Space>j')
  c.q([[
    local p = require('lu5je0.ext.sidebar.state').preview
    assert(p.text_win == original_preview)
    assert(table.concat(vim.api.nvim_buf_get_lines(p.text_buf, 0, -1, false), '\n'):find('picked-change', 1, true))
  ]])
  c.feed('<Space>')
  c.q([[local s=require('lu5je0.ext.sidebar.state'); assert(vim.api.nvim_get_current_win()==s.preview.text_win)]])
  c.feed('q')
  c.q([[local s=require('lu5je0.ext.sidebar.state'); assert(s.preview.text_win==nil and s.preview.text_buf==nil); assert(vim.api.nvim_get_current_win()==s.win)]])
  c.go('picked-rename')
  c.feed('<Space>j')
  c.q([[assert(require('lu5je0.ext.sidebar.state').preview.text_win==nil, 'moving off commit must close details')]])
  c.feed('<Space><Space>')
  c.q([[local s=require('lu5je0.ext.sidebar.state'); assert(vim.api.nvim_get_current_win()==s.preview.text_win)]])
  c.feed('<Esc>')
  c.feed('<Space>')
  c.q([[
    local s=require('lu5je0.ext.sidebar.state')
    _G.details_buf=s.preview.text_buf
    require('lu5je0.ext.sidebar.tabs').switch_to(require('lu5je0.ext.sidebar.tabs').index_of('files'))
    assert(s.preview.text_win==nil and not vim.api.nvim_buf_is_valid(details_buf), 'switching page must release details')
  ]])
  c.feed(',gl<Space>q')
  c.q([[local s=require('lu5je0.ext.sidebar.state'); assert(not s:is_open() and s.preview.text_win==nil)]])
  c.stop()
end)

run('History file Space after opening Files does not wait for timeoutlen', function()
  local c = child('project', 'single', true)
  c.go('picked-change')
  c.feed('l')
  c.go('demo.txt')
  c.feed('<Space>')
  assert(vim.wait(500, function()
    return c.q([[local s=require('lu5je0.ext.sidebar.state'); return s.preview.active and s.diff_preview.win_single~=nil]])
  end, 10), 'file preview must open before the 2000ms mapping timeout')
  c.feed('<Space>')
  c.q([[local s=require('lu5je0.ext.sidebar.state'); assert(vim.api.nvim_get_current_win()==s.diff_preview.win_single)]])
  c.stop()
end)

run('History Space preview uses Changes controls and m marks commits', function()
  local c = child('project')
  c.q([[vim.keymap.set('n', '<Space><Space>', function() error('global double-Space mapping must not run in History') end)]])
  c.go('picked-change')
  c.feed('l')
  c.go('demo.txt')
  c.feed('<Space>')
  c.wait([[
    local d = require('lu5je0.ext.sidebar.state').diff_preview
    return d.win_single ~= nil and d.buf_single ~= nil
      and table.concat(vim.api.nvim_buf_get_lines(d.buf_single, 0, -1, false), '\n'):find('+gamma', 1, true) ~= nil
  ]])
  c.q([[
    local s=require('lu5je0.ext.sidebar.state')
    assert(vim.tbl_count(s.history.selected_commits)==0)
    assert(vim.api.nvim_get_current_win()==s.win)
  ]])
  c.feed('<Space>d')
  c.wait([[local d=require('lu5je0.ext.sidebar.state').diff_preview; return d.win_left~=nil and vim.api.nvim_get_current_win()==d.win_left]])
  c.feed('cq')
  c.wait([[local s=require('lu5je0.ext.sidebar.state'); return s.diff_preview.win_left==nil and vim.api.nvim_get_current_win()==s.win]])
  c.feed('<Space><Space>')
  c.wait([[local s=require('lu5je0.ext.sidebar.state'); local d=s.diff_preview; return d.win_left~=nil and vim.api.nvim_get_current_win()==d.win_left]])
  c.feed('q')
  c.wait([[return vim.api.nvim_get_current_win()==log_win]])
  c.feed('m')
  c.selected(1)
  c.feed('U')
  c.selected(0)
  c.go('picked-rename')
  c.feed('lj<CR>')
  c.q([[assert(vim.api.nvim_get_current_win()~=log_win); assert(vim.api.nvim_buf_get_name(0):find('renamed.txt',1,true))]])
  c.stop()
end)

run('History diff opens empty and fills the same windows', function()
  local c = child('project', 'dual')
  c.go('picked-change')
  c.feed('l')
  c.go('demo.txt')
  c.q([[
    local system=vim.system
    _G.pending_git={}
    vim.system=function(args,opts,done)
      if args[1]=='git' and args[2]=='show' then
        pending_git[#pending_git+1]=function() system(args,opts,done) end
        return {}
      end
      return system(args,opts,done)
    end
    function finish_git()
      local jobs=pending_git
      pending_git={}
      for _,run in ipairs(jobs) do run() end
    end
  ]])
  for _, mode in ipairs { 'dual', 'single' } do
    c.q([[saved_diff_prefs.sidebar_diff_mode=...]], { mode })
    c.feed('<Space>')
    c.q([[
      local d=require('lu5je0.ext.sidebar.state').diff_preview
      _G.loading_win=d.win_single or d.win_left
      _G.loading_right=d.win_right
      _G.loading_style=vim.wo[loading_win].winhighlight
      for _, win in ipairs({loading_win,loading_right}) do
        local border=vim.api.nvim_win_get_config(win).border
        assert(border[1]=='┌' and border[3]=='┐' and border[5]=='┘' and border[7]=='└')
        assert(vim.wo[win].winhighlight:find('NormalFloat:Normal',1,true))
        local lines=vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win),0,-1,false)
        assert(#lines==1 and lines[1]=='')
      end
      assert(#pending_git==2 and d.timer)
    ]])
    c.feed('<Space>')
    c.q([[
      assert(vim.api.nvim_get_current_win()==loading_win)
      finish_git()
    ]])
    c.wait([[
      local d=require('lu5je0.ext.sidebar.state').diff_preview
      local buf=d.buf_single or d.buf_right
      return buf and table.concat(vim.api.nvim_buf_get_lines(buf,0,-1,false),'\n'):find('gamma',1,true)~=nil
    ]])
    c.q([[
      local d=require('lu5je0.ext.sidebar.state').diff_preview
      assert((d.win_single or d.win_left)==loading_win and d.win_right==loading_right)
      assert(vim.wo[loading_win].winhighlight==loading_style)
      assert(vim.api.nvim_get_current_win()==loading_win)
      assert(d.timer==nil)
    ]])
    c.feed('q')
    c.wait([[return vim.api.nvim_get_current_win()==log_win]])
  end
  c.feed('<Space>')
  c.q([[
    local d=require('lu5je0.ext.sidebar.state').diff_preview
    vim.api.nvim_win_close(d.win_single,true)
    finish_git()
  ]])
  c.q([[
    local s=require('lu5je0.ext.sidebar.state')
    assert(s.diff_preview.win_single==nil and s.diff_preview.timer==nil and not s.preview.active)
  ]])
  c.stop()
end)

run('Files Changes Symbols are default tabs while History and Buffers are transient', function()
  local c = child('project')
  c.q([[
    local tabs=require('lu5je0.ext.sidebar.tabs')
    assert(vim.deep_equal(vim.list_slice(tabs.visible_indices(),1,3),{tabs.index_of('files'),tabs.index_of('git_changes'),tabs.index_of('symbols')}))
    assert(not vim.tbl_contains(tabs.visible_indices(),tabs.index_of('buffers')))
    tabs.next_tab()
    assert(require('lu5je0.ext.sidebar.state').active_tab_idx==tabs.index_of('files'))
    tabs.prev_tab()
    assert(require('lu5je0.ext.sidebar.state').active_tab_idx==tabs.index_of('history'))
  ]])
  c.feed(',gs')
  c.q([[
    local tabs=require('lu5je0.ext.sidebar.tabs')
    assert(require('lu5je0.ext.sidebar.state').active_tab_idx==tabs.index_of('git_changes'))
    assert(vim.tbl_contains(require('lu5je0.ext.sidebar.tabs').visible_indices(),tabs.index_of('git_changes')))
  ]])
  c.feed('q,fb')
  c.q([[
    local tabs=require('lu5je0.ext.sidebar.tabs')
    assert(require('lu5je0.ext.sidebar.state').active_tab_idx==tabs.index_of('buffers'))
    assert(vim.tbl_contains(tabs.visible_indices(),tabs.index_of('buffers')))
    assert(vim.deep_equal(vim.list_slice(tabs.visible_indices(),1,3),{tabs.index_of('files'),tabs.index_of('git_changes'),tabs.index_of('symbols')}))
  ]])
  c.feed('q')
  c.q([[
    local tabs=require('lu5je0.ext.sidebar.tabs')
    assert(vim.deep_equal(require('lu5je0.ext.sidebar.tabs').visible_indices(),{tabs.index_of('files'),tabs.index_of('git_changes'),tabs.index_of('symbols')}))
  ]])
  c.feed(',gl')
  c.q([[
    local tabs=require('lu5je0.ext.sidebar.tabs')
    local indices=require('lu5je0.ext.sidebar.tabs').visible_indices()
    assert(not vim.tbl_contains(indices,tabs.index_of('buffers')))
    assert(vim.tbl_contains(indices,tabs.index_of('git_changes')))
  ]])
  c.stop()
end)

run('History sessions belong to their tabpage and release resources on close', function()
  local c = child('project')
  c.go('picked-rename')
  c.feed('<Mark>')
  c.q(
    [[
    _G.first_history = require('lu5je0.ext.sidebar.state').history
    _G.first_tab = vim.api.nvim_get_current_tabpage()
    vim.cmd.tabnew()
    vim.cmd.edit(...)
    require('lu5je0.ext.sidebar.sources.history').open()
    _G.second_history = require('lu5je0.ext.sidebar.state').history
    assert(second_history ~= first_history)
  ]],
    { repo .. '/renamed.txt' }
  )
  c.wait([[return #second_history.commits > 0 and not second_history.loading]])
  c.q([[
    assert(vim.tbl_count(second_history.selected_commits)==0)
    vim.cmd.tabclose()
  ]])
  c.wait([[return second_history.job == nil and not second_history.loading]])
  c.q([[
    assert(vim.api.nvim_get_current_tabpage()==first_tab)
    assert(require('lu5je0.ext.sidebar.state').history == first_history)
    assert(vim.tbl_count(first_history.selected_commits)==1)
  ]])
  c.stop()
end)

run('closing a pending merge invokes cleanup and suppresses late callbacks', function()
  local c = child('project')
  c.q([[
    _G.cleaned=false
    require('lu5je0.ext.git.common.selected-diff').open({
      cleanup=function() _G.cleaned=true end,
      prepare=function(run,done)
        run({'sh','-c','sleep 0.3'},nil,function() done({}) end)
      end,
    })
  ]])
  c.feed('q')
  c.wait([[return #vim.api.nvim_list_tabpages()==1]])
  vim.wait(400, function()
    return false
  end)
  c.q([[
    assert(_G.cleaned)
    assert(#vim.api.nvim_list_tabpages()==1)
    assert(vim.api.nvim_get_current_win()==log_win, vim.inspect({current=vim.api.nvim_get_current_win(), expected=log_win, messages=vim.api.nvim_exec2('messages',{output=true}).output}))
    assert(vim.api.nvim_exec2('messages',{output=true}).output=='', vim.api.nvim_exec2('messages',{output=true}).output)
  ]])
  c.stop()
end)

run('History author filter completes names and emails beyond the initial log', function()
  git { '-c', 'user.name=Ada Example', '-c', 'user.email=ada+review@example.test', 'commit', '--allow-empty', '-qm', 'author-filter-old' }
  git { '-c', 'user.name=Test', '-c', 'user.email=test@example.com', 'commit', '--allow-empty', '-qm', 'author-filter-between' }
  git { '-c', 'user.name=Ada Example', '-c', 'user.email=ada+review@example.test', 'commit', '--allow-empty', '-qm', 'author-filter-new' }
  git { '-c', 'user.name=Test', '-c', 'user.email=test@example.com', 'commit', '--allow-empty', '-qm', 'author-filter-head' }
  local c = child('project')
  c.q([[
    require('lu5je0.ext.git').setup({ project_log = { max_commits = 1 } })
    vim.o.laststatus = 3
    require('lu5je0.ext.statusline').setup()
    function statusline_text()
      return vim.api.nvim_eval_statusline(vim.o.statusline, { winid = vim.api.nvim_get_current_win() }).str
    end
    function author_query()
      return vim.api.nvim_get_current_line():sub(#vim.fn.prompt_getprompt(vim.api.nvim_get_current_buf())+1)
    end
  ]])
  c.feed('r')
  c.wait([[
    local h=require('lu5je0.ext.sidebar.state').history
    return h.loaded and h.limited and #h.commits==1 and h.commits[1].message=='author-filter-head'
  ]])

  local function open_prompt()
    local before = c.q('return statusline_text()')
    contains(before, 'History · ')
    c.feed('f')
    c.wait([[
      local h=require('lu5je0.ext.sidebar.state').history
      return h.filter_prompt and not h.filter_prompt.job and vim.api.nvim_get_current_win()==h.filter_prompt.win
    ]])
    c.q([[
      local s=require('lu5je0.ext.sidebar.state')
      local popup=vim.api.nvim_win_get_config(s.history.filter_prompt.win)
      assert(popup.relative=='win' and popup.win==s.win and popup.bufpos[1]==0 and popup.height==1)
      assert(s.history.display_items[1].type=='filter')
    ]])
    local during = c.q('return statusline_text()')
    assert(during == before, during)
  end

  open_prompt()
  c.feed('<Esc>')
  c.q([[assert(not vim.api.nvim_get_current_line():find('[FILTER]',1,true))]])
  open_prompt()
  c.feed('Ada E<Tab>')
  c.q([[
    assert(author_query()=='Ada Example', vim.inspect(author_query()))
    assert(vim.fn.complete_info({'items'}).items[1].menu=='')
  ]])
  c.feed('<CR>')
  c.wait([[
    local h=require('lu5je0.ext.sidebar.state').history
    return h.loaded and h.limited and #h.commits==1 and h.commits[1].message=='author-filter-new'
  ]])
  c.feed('gglh')
  c.go('author-filter-new')
  c.feed('lh')
  c.q([[assert(vim.api.nvim_buf_get_lines(log_buf,0,1,false)[1]=='[FILTER]: /Ada Example/')]])
  c.feed('ga')
  c.wait([[
    local h=require('lu5je0.ext.sidebar.state').history
    return h.loaded and not h.loading and not h.limited and #h.commits==2 and h.commits[2].message=='author-filter-old'
  ]])
  c.feed('gG')
  c.q([[local h=require('lu5je0.ext.sidebar.state').history; assert(#h.graph_rows==2)]])

  open_prompt()
  c.q([[assert(author_query()=='Ada Example')]])
  c.feed('<C-u>ada+<Tab>')
  c.q([[
    assert(author_query()=='ada+review@example.test', vim.inspect(author_query()))
    assert(vim.fn.complete_info({'items'}).items[1].menu=='')
  ]])
  c.feed('<CR>')
  c.wait([[
    local h=require('lu5je0.ext.sidebar.state').history
    return h.author_filter=='ada+review@example.test' and h.loaded and h.commits[1].message=='author-filter-new'
  ]])

  open_prompt()
  c.feed('<C-u>unused<Esc>')
  c.q([[
    local h=require('lu5je0.ext.sidebar.state').history
    assert(not h.filter_prompt and h.author_filter=='ada+review@example.test')
  ]])
  open_prompt()
  c.feed('<C-u>ADA+REVIEW<CR>')
  c.wait([[
    local h=require('lu5je0.ext.sidebar.state').history
    return h.loaded and h.author_filter=='ADA+REVIEW' and h.commits[1].message=='author-filter-new'
  ]])
  open_prompt()
  c.feed('<C-u>nobody@example.test<CR>')
  c.wait([[return vim.api.nvim_buf_get_lines(log_buf,1,2,false)[1]:find('No commits match the author filter',1,true)~=nil]])
  c.feed('F')
  c.wait([[
    local h=require('lu5je0.ext.sidebar.state').history
    return h.loaded and not h.author_filter and h.commits[1].message=='author-filter-head'
  ]])
  open_prompt()
  c.feed('Ada Example<CR>')
  c.wait([[local h=require('lu5je0.ext.sidebar.state').history; return h.loaded and h.author_filter=='Ada Example']])
  open_prompt()
  c.feed('<C-u><CR>')
  c.wait([[
    local h=require('lu5je0.ext.sidebar.state').history
    return h.loaded and not h.author_filter and h.commits[1].message=='author-filter-head'
  ]])
  c.stop()
end)

run('History author filter cancels completion when the Sidebar closes', function()
  local c = child('project')
  c.q([[
    local model=require('lu5je0.ext.sidebar.sources.history.model')
    model.load_authors=function(_,done)
      _G.finish_author_lookup=done
      return {kill=function() _G.author_lookup_killed=true end}
    end
  ]])
  c.feed('f')
  c.q([[
    local s=require('lu5je0.ext.sidebar.state')
    local prompt=s.history.filter_prompt.win
    vim.api.nvim_win_close(s.win,true)
    assert(author_lookup_killed)
    assert(not s.history.filter_prompt and not vim.api.nvim_win_is_valid(prompt))
    finish_author_lookup({{word='Late completion'}})
    assert(not s.history.filter_prompt)
  ]])
  c.stop()
end)

for _, chan in ipairs(children) do
  pcall(vim.fn.jobstop, chan)
end
vim.fn.delete(repo, 'rf')
print(string.format('%d passed, %d failed', passed, failed))
if failed > 0 then
  os.exit(1)
end
