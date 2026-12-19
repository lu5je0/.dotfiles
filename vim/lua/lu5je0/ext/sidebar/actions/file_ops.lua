local state = require('lu5je0.ext.sidebar.state')
local config = require('lu5je0.ext.sidebar.config')
local view = require('lu5je0.ext.sidebar.view')
local clipboard = require('lu5je0.core.clipboard')
local tree = require('lu5je0.ext.sidebar.sources.files.tree')
local core_buffers = require('lu5je0.core.buffers')
local lifecycle = require('lu5je0.ext.sidebar.lifecycle')
local paste = require('lu5je0.ext.sidebar.actions.paste')

local M = {}

local _mark_ns = vim.api.nvim_create_namespace('sidebar_clipboard')

function M.apply_clipboard_mark()
  if not state:is_buf_valid() then
    return
  end
  vim.api.nvim_buf_clear_namespace(state.buf, _mark_ns, 0, -1)
  local cb = state.files._clipboard
  if not cb then
    return
  end
  local paths = {}
  for _, p in ipairs(cb.paths or {}) do
    paths[p] = true
  end
  local hl = cb.action == 'move' and 'SidebarCut' or 'SidebarCopy'
  local items = state.files.display_items or {}
  for line, item in ipairs(items) do
    if item.node and paths[item.node.abs_path] then
      vim.api.nvim_buf_set_extmark(state.buf, _mark_ns, line - 1, 0, {
        line_hl_group = hl,
      })
    end
  end
end

local function get_current_node(source)
  local item = view.current_item((source or state.files).display_items)
  return item and item.node
end

local function row_nodes(first, last, selected)
  local items = state.files.display_items
  local nodes = {}
  for line = first, last do
    local item = items[line]
    if item and (item.type == 'file' or item.type == 'dir') and (not selected or selected[item.node]) then
      nodes[#nodes + 1] = item.node
    end
  end
  return nodes
end

local function cursor_nodes(visual)
  if not state:is_open() then return {} end
  local line = vim.api.nvim_win_get_cursor(state.win)[1]
  if not visual then return row_nodes(line, line) end
  local anchor = vim.fn.line('v')
  vim.cmd('normal! ' .. vim.keycode('<Esc>'))
  return row_nodes(math.min(anchor, line), math.max(anchor, line))
end

function M.toggle_selection(visual)
  local nodes = cursor_nodes(visual)
  if #nodes == 0 then return end
  local selected = state.files.selected_nodes
  local mark = vim.iter(nodes):any(function(node) return not selected[node] end)
  for _, node in ipairs(nodes) do
    selected[node] = mark or nil
  end
  require('lu5je0.ext.sidebar.sources.files').render()
end

function M.clear_selection()
  state.files.selected_nodes = {}
  require('lu5je0.ext.sidebar.sources.files').render()
end

local function target_paths(visual)
  local selected = state.files.selected_nodes
  local nodes
  if not visual and next(selected) then
    nodes = row_nodes(1, #state.files.display_items, selected)
  else
    nodes = cursor_nodes(visual)
  end

  -- Tree order keeps descendants together. Process each selected subtree once.
  local paths = {}
  for _, node in ipairs(nodes) do
    if #paths == 0 or not vim.startswith(node.abs_path, paths[#paths] .. '/') then
      paths[#paths + 1] = node.abs_path
    end
  end
  return paths
end

local function get_parent_dir()
  local node = get_current_node()
  if not node then
    return vim.fn.getcwd()
  end
  if node.type == 'directory' and node.expanded then
    return node.abs_path
  end
  return vim.fs.dirname(node.abs_path)
end

local function refresh()
  local files = require('lu5je0.ext.sidebar.sources.files')
  files.refresh()
end

local function ensure_dir(dir)
  if vim.fn.isdirectory(dir) == 1 then return true end
  local ok, result = pcall(vim.fn.mkdir, dir, 'p')
  if ok and result == 1 then return true end
  vim.notify('Cannot create directory: ' .. dir .. (ok and '' or '\n' .. result), vim.log.levels.ERROR)
  return false
end

local function file_input(opts, apply)
  local ctx = lifecycle.capture()
  vim.ui.input(opts, function(path)
    if not path or path == '' then return end
    if not lifecycle.is_current(ctx) then
      return vim.notify('Operation cancelled: file tree changed', vim.log.levels.WARN)
    end
    apply(path)
  end)
end

function M.create_file()
  local dir = get_parent_dir()
  file_input({ prompt = 'Create file: ', default = dir .. '/' }, function(path)
    if path == dir .. '/' then return end
    if not ensure_dir(vim.fs.dirname(path)) then return end
    local fd, err = vim.uv.fs_open(path, 'wx', 420)
    if not fd then return vim.notify(err, vim.log.levels.ERROR) end
    vim.uv.fs_close(fd)
    refresh()
  end)
end

function M.create_dir()
  local dir = get_parent_dir()
  file_input({ prompt = 'Create directory: ', default = dir .. '/' }, function(path)
    if path == dir .. '/' then return end
    if vim.uv.fs_lstat(path) then return vim.notify('Already exists: ' .. path, vim.log.levels.WARN) end
    if ensure_dir(path) then refresh() end
  end)
end

function M.rename()
  local node = cursor_nodes(false)[1]
  if not node then return vim.notify('Select a file or directory to rename', vim.log.levels.WARN) end
  local dir = vim.fs.dirname(node.abs_path)

  file_input({ prompt = 'Rename: ', default = node.name, completion = 'file' }, function(new_name)
    if new_name == node.name then return end
    local new_path = vim.fs.joinpath(dir, new_name)
    local src, err = vim.uv.fs_lstat(node.abs_path)
    if not src then return vim.notify(err, vim.log.levels.ERROR) end
    if vim.startswith(new_path, node.abs_path .. '/') then
      return vim.notify('Cannot move a directory into itself: ' .. node.abs_path, vim.log.levels.WARN)
    end
    local dst = vim.uv.fs_lstat(new_path)
    local is_case_rename = dst and new_path:lower() == node.abs_path:lower() and src.dev == dst.dev and src.ino == dst.ino
    if dst and not is_case_rename then
      vim.notify('Already exists: ' .. new_path, vim.log.levels.WARN)
      return
    end
    if not ensure_dir(vim.fs.dirname(new_path)) then return end
    local move = is_case_rename and vim.uv.fs_rename or require('lu5je0.ext.sidebar.sources.files.fs-edit.publish').move
    local ok, move_err = move(node.abs_path, new_path)
    if not ok then return vim.notify('Rename failed: ' .. move_err, vim.log.levels.ERROR) end
    core_buffers.rename_buffers(node.abs_path, new_path)
    refresh()
  end)
end

local function is_deleted(path, deleted)
  if deleted[path] then return true end
  for parent in vim.fs.parents(path) do
    if deleted[parent] then return true end
  end
  return false
end

local function close_bufs_under(deleted)
  local bufs_to_delete = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local buf_path = vim.api.nvim_buf_get_name(buf)
    if buf_path ~= '' and is_deleted(buf_path, deleted) then
      bufs_to_delete[buf] = true
    end
  end

  if not next(bufs_to_delete) then
    return
  end

  local affected = {}
  local has_safe = false
  local tabpage = vim.api.nvim_get_current_tabpage()
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tabpage)) do
    if win ~= state.win then
      local wc = vim.api.nvim_win_get_config(win)
      if wc.relative == '' then
        local buf = vim.api.nvim_win_get_buf(win)
        if vim.bo[buf].buftype == '' or vim.bo[buf].buflisted then
          if bufs_to_delete[buf] then
            affected[#affected + 1] = win
          else
            has_safe = true
          end
        end
      end
    end
  end

  if has_safe then
    -- other usable windows exist, just close the affected ones
    for _, win in ipairs(affected) do
      vim.api.nvim_win_close(win, true)
    end
  elseif #affected > 0 then
    -- all usable windows show the deleted file; keep one with an empty buffer to avoid sidebar becoming the sole window
    vim.api.nvim_win_set_buf(affected[1], vim.api.nvim_create_buf(true, false))
    for i = 2, #affected do
      vim.api.nvim_win_close(affected[i], true)
    end
  end

  for buf, _ in pairs(bufs_to_delete) do
    if vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
  end
end

local function collect_delete_fallbacks(deleted)
  local items = state.files.display_items
  local line = vim.api.nvim_win_get_cursor(state.win)[1]
  local function nearest(first, last, step)
    for i = first, last, step do
      local item = items[i]
      if item.node and item.type ~= 'root' and not is_deleted(item.node.abs_path, deleted) then
        return item.node.abs_path
      end
    end
  end
  local path = nearest(line, #items, 1) or nearest(line - 1, 1, -1)
  return { path }
end

local function confirm_delete(paths, use_trash)
  local target = #paths == 1 and tree.rel_to_cwd(paths[1]) or (#paths .. ' items')
  local prompt = use_trash and ('Trash ' .. target .. '?') or ('Delete ' .. target .. '? (permanent)')
  if #paths > 1 then
    for i = 1, math.min(5, #paths) do
      prompt = prompt .. '\n  ' .. tree.rel_to_cwd(paths[i])
    end
    if #paths > 5 then prompt = prompt .. '\n  …' end
  end
  return vim.fn.confirm(prompt, '&Yes\n&No', 2) == 1
end

local function delete_paths(paths)
  local use_trash = vim.fn.executable('q-trash') == 1
  if #paths == 0 or not confirm_delete(paths, use_trash) then return end

  local deleted = {}
  if use_trash then
    local result = vim.system(vim.list_extend({ 'q-trash', 'rm', '-rf' }, paths)):wait()
    for _, path in ipairs(paths) do
      -- q-trash may move only part of a batch. Keep buffers for failed paths.
      if result.code == 0 or select(3, vim.uv.fs_lstat(path)) == 'ENOENT' then
        deleted[path] = true
      end
    end
    if result.code ~= 0 then vim.notify('Trash failed: ' .. (result.stderr or ''), vim.log.levels.ERROR) end
  else
    for _, path in ipairs(paths) do
      if vim.fn.delete(path, 'rf') == 0 then
        deleted[path] = true
      else
        vim.notify('Delete failed: ' .. path, vim.log.levels.ERROR)
      end
    end
  end
  if not next(deleted) then return end
  local fallbacks = collect_delete_fallbacks(deleted)
  close_bufs_under(deleted)
  require('lu5je0.ext.sidebar.sources.files').refresh_after_delete(paths[1], fallbacks)
end

function M.delete()
  delete_paths(target_paths())
end

function M.delete_visual()
  delete_paths(target_paths(true))
end

local function set_clipboard(action, visual)
  local paths = target_paths(visual)
  if #paths == 0 then return end
  local cb, err = paste.clipboard(action, paths)
  if not cb then return vim.notify(err, vim.log.levels.WARN) end
  state.files._clipboard = cb
  if not visual and next(state.files.selected_nodes) then
    -- Replace the consumed checkmarks with the clipboard highlights.
    M.clear_selection()
  else
    M.apply_clipboard_mark()
  end
  vim.cmd('redrawstatus')
  local label = action == 'move' and 'Cut' or 'Copy'
  local target = #paths == 1 and vim.fs.basename(paths[1]) or (#paths .. ' items')
  print(label .. ': ' .. target)
end

function M.cut()
  set_clipboard('move')
end

function M.copy()
  set_clipboard('copy')
end

function M.cut_visual()
  set_clipboard('move', true)
end

function M.copy_visual()
  set_clipboard('copy', true)
end

function M.paste()
  local cb = state.files._clipboard
  if not cb or #cb.paths == 0 then
    return vim.notify('Nothing in clipboard', vim.log.levels.WARN)
  end
  local node = get_current_node()
  if not node then return vim.notify('Select a destination in the file tree', vim.log.levels.WARN) end
  local dir = node.type == 'directory' and node.abs_path or vim.fs.dirname(node.abs_path)

  local function run(requested)
    local plan, err, conflict = paste.plan(cb, dir, requested)
    if conflict then
      file_input({ prompt = 'Target exists. Rename to: ', default = conflict }, function(dest)
        if state.files._clipboard ~= cb then
          return vim.notify('Paste cancelled: clipboard changed', vim.log.levels.WARN)
        end
        run(dest)
      end)
      return
    end
    if not plan then return vim.notify('Paste cancelled: ' .. err, vim.log.levels.WARN) end

    local done, failure, renamed = paste.execute(cb, plan)
    if failure then
      -- Never repeat successful copies or moves on retry.
      cb.paths = vim.list_slice(cb.paths, done + 1)
      vim.notify(('Paste stopped after %d/%d. %d left in clipboard.\n%s'):format(done, #plan, #cb.paths, failure), vim.log.levels.ERROR)
    else
      state.files._clipboard = nil
      if done > 1 then
        print(('Pasted: %d items'):format(done) .. (renamed > 0 and (' (%d renamed)'):format(renamed) or ''))
      end
    end
    refresh()
  end

  run()
end

-- Sidebar trees expose a path on the row. Symbols and Undo track an editor buffer.
function M.current_path()
  local source = state[config.tabs[state.active_tab_idx].id]
  if source.target_buf and vim.api.nvim_buf_is_valid(source.target_buf) then
    return vim.api.nvim_buf_get_name(source.target_buf)
  end
  local node = get_current_node(source)
  if not node then return end
  if node.buf and (not vim.api.nvim_buf_is_valid(node.buf) or vim.bo[node.buf].buftype ~= '') then return end
  return node.abs_path, node.type == 'directory'
end

local function copy(value)
  clipboard.set(value)
  print('Copied: ' .. value)
end

local function locate(id, target)
  local tabs = require('lu5je0.ext.sidebar.tabs')
  require('lu5je0.ext.sidebar').locate_in_tab(tabs.index_of(id), target)
end

local function locate_buffer(path, directory)
  if not path or path == '' or directory then return locate('buffers') end
  for _, buf in ipairs(core_buffers.valid_buffers()) do
    if vim.api.nvim_buf_get_name(buf) == path then
      locate('buffers', { buf = buf })
      return
    end
  end
  vim.notify('Buffer not open: ' .. path, vim.log.levels.WARN)
end

local function exists(path)
  if vim.uv.fs_stat(path) then return true end
  vim.notify('Path not found: ' .. path, vim.log.levels.WARN)
  return false
end

local function open_source(path, directory)
  if directory or not exists(path) or vim.fn.filereadable(path) ~= 1 then return end
  return require('lu5je0.ext.sidebar.window').open_file(path)
end

local function system_open(path)
  if not exists(path) then return end
  local cmd = 'xdg-open'
  if vim.fn.has('mac') == 1 then
    cmd = 'open'
  elseif vim.fn.has('wsl') == 1 then
    cmd = 'wslview'
  end
  vim.system({ cmd, path }, { detach = true })
end

local function open_terminal(path, directory)
  local dir = directory and path or vim.fs.dirname(path)
  if vim.fn.isdirectory(dir) ~= 1 then return vim.notify('Directory not found: ' .. dir, vim.log.levels.WARN) end
  require('lu5je0.ext.terminal').send_to_terminal('cd ' .. vim.fn.shellescape(dir), { go_back = 0 })
end

local actions = {
  yn = {
    'Copy name',
    function(path)
      copy(vim.fs.basename(path))
    end,
  },
  yp = { 'Copy absolute path', copy },
  yP = {
    'Copy relative path',
    function(path)
      copy(vim.fn.fnamemodify(path, ':~:.'))
    end,
  },
  t = { 'Open terminal', open_terminal },
  gx = { 'System open', system_open },
  ['<leader>fe'] = {
    'Locate in files',
    function(path)
      if exists(path) then
        locate('files', { path = path })
      end
    end,
  },
  ['<leader>fb'] = { 'Locate in buffers', locate_buffer, allow_empty = true },
  ['<leader>gs'] = {
    'Locate in changes',
    function(path, directory)
      locate('git_changes', { path = not directory and path or nil })
    end,
    allow_empty = true,
  },
  ['<leader>fs'] = {
    'Show file symbols',
    function(path, directory)
      if open_source(path, directory) then
        locate('symbols')
      end
    end,
  },
  ['<leader>gL'] = {
    'Show file history',
    function(path, directory)
      if open_source(path, directory) then
        require('lu5je0.ext.git.line-log').show_file()
      end
    end,
  },
}

function M.keymaps(keys, resolve)
  resolve = resolve or M.current_path
  local maps = {}
  for _, lhs in ipairs(keys) do
    local action = assert(actions[lhs], 'Unknown file action: ' .. lhs)
    local desc, handler = unpack(action)
    local function run()
      local path, directory = resolve()
      -- Buffers and Changes also work as tab switches from headings.
      if (not path or path == '') and not action.allow_empty then
        return
      end
      handler(path, directory)
    end
    maps[#maps + 1] = { lhs, run, desc = desc }
  end
  return maps
end

function M.bind(buf, keys, resolve)
  for _, km in ipairs(M.keymaps(keys, resolve)) do
    vim.keymap.set('n', km[1], km[2], { buffer = buf, nowait = true, silent = true, desc = km.desc })
  end
end

return M
