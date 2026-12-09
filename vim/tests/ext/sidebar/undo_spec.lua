local api = vim.api
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h:h:h')
vim.opt.runtimepath:prepend(root .. '/vim')
vim.g.mapleader = ','
vim.o.hidden = true
local r = dofile(root .. '/vim/tests/ext/sidebar/helpers.lua').make_runner()
local preferences = {}
package.loaded['lu5je0.ext.env-keeper'] = {
  get = function(key, default)
    if preferences[key] ~= nil then
      return preferences[key]
    end
    return default
  end,
  set = function(key, value)
    preferences[key] = value
  end,
}

package.loaded['nvim-web-devicons'] = {
  get_icon = function(_, ext, opts)
    if ext == 'lua' then
      return '', 'DevIconLua'
    end
    if opts.default then
      return '', 'DevIconDefault'
    end
  end,
}

local loader = require('lu5je0.ext.loader')
local load = loader.ext_load
loader.ext_load = function(opts)
  if opts.name == 'sidebar' then
    load(opts)
  end
end
require('lu5je0.ext-config')
loader.ext_load = load

local state = require('lu5je0.ext.sidebar.state')
local tabs = require('lu5je0.ext.sidebar.tabs')
local defaults = { tabs.index_of('files'), tabs.index_of('git_changes'), tabs.index_of('symbols') }
local undo_idx = tabs.index_of('undo')
local fixture = vim.fn.tempname()
vim.fn.mkdir(fixture, 'p')
vim.cmd.tcd { args = { fixture } }

local function press(key)
  api.nvim_feedkeys(vim.keycode(key), 'mx', false)
end

local function wait_for(predicate)
  r.assert_truthy(vim.wait(2000, predicate, 10))
end

local function set_text(buf, text)
  api.nvim_buf_set_lines(buf, 0, -1, false, { text })
  vim.bo[buf].undolevels = vim.bo[buf].undolevels
end

local function row_for(seq)
  for row, item in ipairs(state.undo.display_items) do
    if item.node and item.node.seq == seq then
      return row, item.node
    end
  end
  error('missing undo sequence ' .. seq)
end

local function undo_marks()
  local ns = require('lu5je0.ext.sidebar.view').ns_id()
  return api.nvim_buf_get_extmarks(state.buf, ns, 0, -1, { details = true })
end

local function highlighted_rows()
  local rows = {}
  for _, mark in ipairs(undo_marks()) do
    if mark[4].hl_group == 'SidebarUndoCurrent' then
      rows[#rows + 1] = mark[2] + 1
    end
  end
  return rows
end

local source_win = api.nvim_get_current_win()
local source_buf = api.nvim_get_current_buf()

r.run('first <leader>fu opens a transient Undo page and renders alternate branches', function()
  r.assert_eq(tabs.visible_indices(), defaults)
  r.assert_eq(package.loaded['lu5je0.ext.sidebar'], nil)
  api.nvim_buf_set_name(source_buf, fixture .. '/init.lua')
  set_text(source_buf, 'first')
  set_text(source_buf, 'second')
  vim.cmd('silent write')
  set_text(source_buf, 'first branch')
  vim.cmd('silent undo 2')
  set_text(source_buf, 'second branch')
  vim.cmd('silent write')

  press('<leader>fu')
  wait_for(function()
    api.nvim_feedkeys('', 'x', false)
    return state.active_tab_idx == undo_idx and state:is_open()
  end)
  r.assert_eq(tabs.visible_indices(), { defaults[1], defaults[2], defaults[3], undo_idx })
  r.assert_eq(api.nvim_get_current_win(), state.win)
  r.assert_eq(state.undo.target_buf, source_buf)
  r.assert_truthy(vim.wo[state.win].winbar:find(' Undo', 1, true))
  local row, newer = row_for(4)
  local _, older = row_for(3)
  r.assert_eq(newer.parents, '2')
  r.assert_eq(older.parents, '2')
  r.assert_eq(api.nvim_win_get_cursor(state.win)[1], row)
  local sidebar_win = state.win
  press('<leader>fu')
  r.assert_eq(state.win, sidebar_win)
  api.nvim_set_current_win(source_win)
  press('<leader>fu')
  r.assert_eq(api.nvim_get_current_win(), sidebar_win)
  r.assert_eq(state.active_tab_idx, undo_idx)
  local lines = api.nvim_buf_get_lines(state.buf, 0, -1, false)
  r.assert_eq(lines[1], '   init.lua')
  local text = table.concat(lines, '\n')
  r.assert_truthy(text:find('│', 1, true) and text:find('─', 1, true))
  for line, item in ipairs(state.undo.display_items) do
    if item.node then
      r.assert_eq(lines[line]:match(' (%d+)$'), tostring(item.node.seq))
    end
  end
  r.assert_eq(highlighted_rows(), { row })
  local current_hl = api.nvim_get_hl(0, { name = 'SidebarUndoCurrent', link = false })
  r.assert_truthy(current_hl.fg and current_hl.bold and not current_hl.bg)
  local suffixes = {}
  local graph_colors = {}
  for _, mark in ipairs(undo_marks()) do
    if mark[4].virt_text then
      suffixes[mark[2] + 1] = mark[4].virt_text
    end
    if mark[4].hl_group and mark[4].end_col > mark[3] then
      graph_colors[mark[4].hl_group] = true
    end
  end
  r.assert_truthy(graph_colors.SidebarHistoryGraphCommit and graph_colors.SidebarHistoryGraph0)
  r.assert_eq(suffixes[row_for(2)][3], { 's', 'SidebarUndoSaved' })
  r.assert_eq(suffixes[row][3], { 'S', 'SidebarUndoLastSaved' })
  r.assert_eq(#suffixes[row], 3)
  r.assert_eq(suffixes[row_for(3)][3], { ' ' })
  for _, group in ipairs { 'SidebarUndoSaved', 'SidebarUndoLastSaved' } do
    local hl = api.nvim_get_hl(0, { name = group, link = false })
    r.assert_truthy(hl.fg and not hl.bg)
  end
  local timestamp = suffixes[row][1]
  r.assert_truthy(timestamp and timestamp[1]:match('^%(%d+ seconds? ago%)$'))
  r.assert_eq(timestamp[2], 'SidebarUndoTime')
end)

r.run('Space diffs a node against its parent, Enter restores it, and J/K step across branches', function()
  local tick = api.nvim_buf_get_changedtick(source_buf)
  api.nvim_win_set_cursor(state.win, { row_for(0), 0 })
  press('<Space>')
  r.assert_truthy(not state.preview.active)
  api.nvim_win_set_cursor(state.win, { row_for(3), 0 })
  press('<Space>')
  local diff = state.diff_preview
  r.assert_truthy(diff.win_left and diff.win_right)
  r.assert_eq(api.nvim_buf_get_lines(diff.buf_left, 0, -1, false), { 'second' })
  r.assert_eq(api.nvim_buf_get_lines(diff.buf_right, 0, -1, false), { 'first branch' })

  press('c')
  r.assert_eq(preferences.sidebar_diff_changes_only, true)
  r.assert_eq(vim.wo[diff.win_left].foldenable, true)
  press('d')
  r.assert_truthy(diff.win_single and api.nvim_win_is_valid(diff.win_single))
  r.assert_eq(preferences.sidebar_diff_changes_only, true)
  r.assert_truthy(vim.tbl_contains(api.nvim_buf_get_lines(diff.buf_single, 0, -1, false), '+first branch'))
  r.assert_eq(api.nvim_get_current_win(), state.win)
  press('c')
  press('d')
  r.assert_eq(preferences.sidebar_diff_changes_only, false)
  r.assert_truthy(diff.win_left and diff.win_right)
  r.assert_eq(vim.wo[diff.win_left].foldenable, false)
  r.assert_truthy(state.preview.active)
  r.assert_eq(api.nvim_get_current_win(), state.win)

  r.assert_eq(vim.fn.undotree(source_buf).seq_cur, 4)
  r.assert_eq(api.nvim_buf_get_changedtick(source_buf), tick)
  press('<CR>')
  r.assert_eq(vim.fn.undotree(source_buf).seq_cur, 3)
  r.assert_eq(api.nvim_buf_get_lines(source_buf, 0, -1, false), { 'first branch' })
  r.assert_eq(api.nvim_get_current_win(), state.win)
  r.assert_eq(state.diff_preview.win_left, nil)

  api.nvim_win_set_cursor(state.win, { row_for(0), 0 })
  press('K')
  r.assert_eq(vim.fn.undotree(source_buf).seq_cur, 4)
  r.assert_eq(api.nvim_buf_get_lines(source_buf, 0, -1, false), { 'second branch' })
  r.assert_eq(api.nvim_win_get_cursor(state.win)[1], (row_for(4)))
  press('<Space>')
  r.assert_eq(api.nvim_buf_get_lines(diff.buf_left, 0, -1, false), { 'second' })
  r.assert_eq(api.nvim_buf_get_lines(diff.buf_right, 0, -1, false), { 'second branch' })
  press('J')
  r.assert_eq(vim.fn.undotree(source_buf).seq_cur, 3)
  r.assert_eq(api.nvim_buf_get_lines(source_buf, 0, -1, false), { 'first branch' })
  r.assert_eq(api.nvim_win_get_cursor(state.win)[1], (row_for(3)))
  r.assert_eq(highlighted_rows(), { (row_for(3)) })
end)

r.run('Undo follows the editor, survives <leader>e and disappears on close', function()
  api.nvim_set_current_win(source_win)
  vim.cmd('enew')
  local second = api.nvim_get_current_buf()
  wait_for(function()
    return state.undo.target_buf == second
  end)
  r.assert_eq(api.nvim_buf_get_lines(state.buf, 0, -1, false), { '   [No Name]', '◎ 0' })
  local original_timestamp
  for _, mark in ipairs(undo_marks()) do
    if mark[2] == 1 and mark[4].virt_text then
      original_timestamp = mark[4].virt_text[1]
    end
  end
  r.assert_eq(original_timestamp, { '(Original)', 'SidebarUndoTime' })
  set_text(second, 'new buffer edit')
  api.nvim_exec_autocmds('TextChanged', { buffer = second })
  wait_for(function()
    return state.undo.tree.seq_cur == 1
  end)
  r.assert_eq(state.undo.tree.seq_cur, 1)
  api.nvim_buf_set_name(second, fixture .. '/saved.txt')
  vim.cmd('silent write')
  wait_for(function()
    return state.undo.tree.save_last == 1
  end)

  api.nvim_set_current_win(state.win)
  local cursor = { row_for(0), 0 }
  api.nvim_win_set_cursor(state.win, cursor)
  press('<leader>e')
  r.assert_truthy(not state:is_open())
  press('<leader>e')
  r.assert_eq(state.active_tab_idx, undo_idx)
  r.assert_eq(api.nvim_win_get_cursor(state.win), cursor)
  r.assert_eq(api.nvim_get_current_win(), source_win)

  api.nvim_set_current_win(state.win)
  press('q')
  r.assert_truthy(not state:is_open())
  r.assert_eq(tabs.visible_indices(), defaults)
end)

r.run('Undo reuses the existing Sidebar and follows the remaining editor when its source closes', function()
  local remaining = api.nvim_get_current_buf()
  vim.cmd.vnew()
  local closing = api.nvim_get_current_win()
  set_text(api.nvim_get_current_buf(), 'split edit')
  require('lu5je0.ext.sidebar').open_tab(tabs.index_of('files'), { focus = false })
  local sidebar_win = state.win
  press('<leader>fu')
  r.assert_eq(state.win, sidebar_win)
  r.assert_eq(state.undo.target_win, closing)
  api.nvim_win_close(closing, true)
  wait_for(function()
    return state.undo.target_buf == remaining
  end)
  r.assert_eq(state.active_tab_idx, undo_idx)
  press('q')
end)

vim.fn.delete(fixture, 'rf')
r.finish()
