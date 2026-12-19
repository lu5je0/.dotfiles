-- Files source: workspace file tree.
local state = require('lu5je0.ext.sidebar.state')
local config = require('lu5je0.ext.sidebar.config')
local tabs = require('lu5je0.ext.sidebar.tabs')
local filter_prompt = require('lu5je0.ext.sidebar.filter_prompt')
local lifecycle = require('lu5je0.ext.sidebar.lifecycle')
local folds = require('lu5je0.ext.sidebar.folds')
local source_base = require('lu5je0.ext.sidebar.source_base')
local view = require('lu5je0.ext.sidebar.view')

local expand = require('lu5je0.ext.sidebar.sources.files.expand')
local tree = require('lu5je0.ext.sidebar.sources.files.tree')
local watcher = require('lu5je0.ext.sidebar.watcher')
local git = require('lu5je0.ext.sidebar.sources.files.git')
local git_status = require('lu5je0.ext.sidebar.git_status')
local info = require('lu5je0.ext.sidebar.sources.files.info')

local M = { preview_kind = 'file' }

-- ── source spec ─────────────────────────────────────────

local spec = { id = 'files', state_key = 'files' }
M._spec = spec

local function ensure_root()
  if not state.files.root or state.files.root.abs_path ~= vim.fn.getcwd() then
    tree.build_root()
  end
end

local function file_suffix(node)
  local g = git.status_for_node(node)
  if g then return g.glyph, g.hl end
end

local function dir_suffix(node)
  if node.expanded then return end
  local g = git.status_for_node(node)
  if not g then return end
  local hl = g.hl == 'SidebarGitDirty' and 'SidebarGitDirectoryDirty' or g.hl
  return g.glyph, hl
end

local function dotfile_hl(node)
  if tree.is_dotfile(node.name) then
    return 'SidebarDotfile'
  end
end

function spec.build(ts, ctx)
  local header = filter_prompt.header(ts, ts.live_filter)
  if ctx.header_only then return {}, header end
  ensure_root()
  tree.prepare_tree(ts.root)

  header = header or { lines = {}, items = {}, highlights = {} }
  local cwd = vim.fn.getcwd()
  local row = #header.lines
  header.lines[row + 1] = cwd == '/' and '/..' or vim.fn.fnamemodify(cwd, ':~') .. '/..'
  header.items[row + 1] = { type = 'root', node = ts.root, line_idx = row }
  header.highlights[#header.highlights + 1] = { line = row, hl = 'SidebarRootFolder', col_start = 0, col_end = -1 }
  return ts.root.children or {}, header
end

function spec.render_opts(ts, ctx)
  if ctx.header_only then return end
  local reveal = ctx.reveal_path or ts.reveal_path
  return {
    filter = tree.make_filter(reveal),
    file_suffix = file_suffix,
    dir_suffix = dir_suffix,
    node_hl = dotfile_hl,
    node_context_hl = 'SidebarDotfileDescendant',
    compress_dirs = ts.compress_dirs or false,
  }
end

function spec.decorate(ts, _, items, _, virt_texts, ctx)
  if ctx.header_only or not next(ts.selected_nodes) then return end
  -- Combine both indicators in one right-aligned extmark so the check stays last.
  local suffixes = {}
  for _, vt in ipairs(virt_texts) do
    suffixes[vt.line] = vt.virt_text
  end
  -- Never leave a hidden deletion target after folding or filtering.
  local visible = {}
  for _, item in ipairs(items) do
    if ts.selected_nodes[item.node] then
      visible[item.node] = true
      local suffix = suffixes[item.line_idx]
      if suffix then
        suffix[#suffix + 1] = { ' ' }
      else
        suffix = {}
        virt_texts[#virt_texts + 1] = { line = item.line_idx, virt_text = suffix }
      end
      suffix[#suffix + 1] = { config.files.selection_glyph, 'SidebarFileSelected' }
    end
  end
  ts.selected_nodes = visible
end

function spec.post_flush(_ts, ctx)
  if ctx.header_only then return end
  watcher.sync_files(vim.api.nvim_get_current_tabpage())
  require('lu5je0.ext.sidebar.actions.file_ops').apply_clipboard_mark()
end

-- ── public render ───────────────────────────────────────

function M.render(opts)
  if not state.valid_cwd() then return lifecycle.missing_directory(state.tab()) end
  source_base.render(spec, opts or {})
end

local function apply_filter(files, query)
  local pattern = query ~= '' and query or nil
  if pattern == files.live_filter then return false end
  files.live_filter = pattern
  M.render()
  return true
end

local function open_filter()
  local ctx = lifecycle.capture()
  local files = ctx.state.files
  filter_prompt.open(ctx, spec, files.live_filter, function(query)
    return apply_filter(files, query)
  end)
end

local function render_keep_cursor()
  local items = state.files.display_items
  local cursor = vim.api.nvim_win_get_cursor(state.win)
  M.render()
  if items[cursor[1]] and items[cursor[1]].node then
    view.restore_cursor(items, state.files.display_items, cursor)
  end
end

-- getcwd() resolves directory aliases such as /var -> /private/var on macOS.
-- Keep paths already visible in the tree and preserve symlink file names.
local function locate_path(path)
  local cwd = vim.fn.getcwd()
  if vim.fs.relpath(cwd, path) then return path, true end
  local dir = M.anchor_dir(path)
  local real = vim.uv.fs_realpath(dir)
  if not real then return path, false end
  local resolved = dir == path and real or vim.fs.joinpath(real, vim.fs.basename(path))
  return resolved, vim.fs.relpath(cwd, resolved) ~= nil
end

function M.prepare_locate(target)
  if vim.fn.filereadable(target.path) ~= 1 then
    local fs_edit = require('lu5je0.ext.sidebar.sources.files.fs-edit')
    local session = fs_edit._sessions and fs_edit._sessions[target.buf]
    target.path = session and session.root_dir or nil
  end
  if not target.path then return true end
  local inside
  target.path, inside = locate_path(target.path)
  if not inside then
    local dir = M.anchor_dir(target.path)
    return vim.fn.confirm('Target is outside cwd. Change directory to ' .. dir .. '?', '&Yes\n&No', 2) == 1
  end
  return true
end

function M.locate(_ctx, target)
  if not target.path then return end
  M.find_file(target.path)
  vim.cmd('normal! zz')
end

function M.leave(ctx)
  expand.cancel(ctx.state.files)
  filter_prompt.close(ctx.state.files)
  ctx.state.files.selected_nodes = {}
end
M.dispose = M.leave

-- Walk a reveal_path up to its nearest still-existing ancestor. Returns nil
-- only when no ancestor (including '/') exists. Lets reveal-anchored renders
-- survive when the originally revealed file gets deleted underfoot.
local function downgrade_reveal_path(p)
  while p and p ~= '' do
    if vim.uv.fs_stat(p) then return p end
    local parent = vim.fs.dirname(p)
    if parent == p then return nil end
    p = parent
  end
  return nil
end

function M.refresh_for(tabpage, force_render)
  if not vim.api.nvim_tabpage_is_valid(tabpage) then return end
  local tab_state = state.tab_for(tabpage)
  local ts = tab_state.files
  local changed = ts.root and tree.rescan_node(ts.root)
  ts.reveal_path = downgrade_reveal_path(ts.reveal_path)
  if force_render or (changed and tab_state.active_tab_idx == tabs.index_of('files')) then
    local old_items = ts.display_items
    git_status.render_active(tabpage)
    if vim.api.nvim_get_current_tabpage() == tabpage and state:is_open()
      and tab_state.active_tab_idx == tabs.index_of('files') then
      view.restore_cursor(old_items, ts.display_items)
    end
  end
  watcher.sync_files(tabpage)
  git_status.refresh_for(tabpage, function(_, status_changed)
    if status_changed then git_status.render_active(tabpage) end
  end)
end

-- ── open / close glue ───────────────────────────────────

local function compress_descend(node)
  local filter = tree.make_filter(state.files.reveal_path)
  while node.children do
    local visible_dir = nil
    local visible_count = 0
    for _, c in ipairs(node.children) do
      if filter(c) then
        visible_count = visible_count + 1
        if visible_count > 1 then break end
        if c.type == 'directory' then
          visible_dir = c
        end
      end
    end
    if visible_count ~= 1 or not visible_dir then break end
    tree.ensure_children(visible_dir)
    visible_dir.expanded = true
    node = visible_dir
  end
end

spec.open = {
  is_expandable = function(it) return it.type == 'dir' end,
  is_expanded = function(it) return it.node.expanded end,
  expand = function(it)
    tree.ensure_children(it.node)
    it.node.expanded = true
    if state.files.compress_dirs then
      compress_descend(it.node)
    end
  end,
  on_already_expanded = function(item)
    local items = state.files.display_items
    local cur_line = vim.api.nvim_win_get_cursor(state.win)[1]
    local next_item = items[cur_line + 1]
    if not next_item or next_item.type == 'root' or next_item.type == 'filter'
      or (next_item.node and next_item.node.abs_path
        and not vim.startswith(next_item.node.abs_path, item.node.abs_path .. '/')) then
      return
    end
    local target = require('lu5je0.ext.sidebar.window').get_target_win()
    if target then vim.api.nvim_set_current_win(target) end
  end,
  on_file = function(it)
    require('lu5je0.ext.sidebar.window').open_file(it.node.abs_path)
  end,
}

spec.close = {
  is_closeable = function(it) return it.type == 'dir' and it.node.expanded end,
  close = function(it)
    local first = it.dir_chain and it.dir_chain[1] or it.node
    first.expanded = false
  end,
  subtree = function(item, root)
    M.cancel_expand()
    folds.set_subtree(item.type == 'root' and (root.children or {}) or { root }, false)
  end,
}

function M.open_node()
  if not state:is_open() then return end
  local line = vim.api.nvim_win_get_cursor(state.win)[1]
  local item = state.files.display_items[line]
  if item and item.type == 'root' then
    M.cd_parent()
    return
  end
  source_base.open_node(spec, M.render)
end

function M.close_node()
  M.cancel_expand()
  source_base.close_node(spec, M.render)
end

function M.open_fold()
  source_base.open_node(spec, render_keep_cursor, true)
end

function M.open_node_recursive()
  local item = view.current_item(state.files.display_items)
  if item and (item.type == 'dir' or item.type == 'root') then
    expand.start(item.node, render_keep_cursor)
  end
end

function M.expand_all()
  if state:is_open() then expand.start(state.files.root, render_keep_cursor) end
end

function M.cancel_expand()
  return expand.cancel(state.files)
end

-- ── cwd / cursor management ─────────────────────────────

local function focus_root()
  local first = state.files.display_items[1]
  local row = first and first.type == 'filter' and 2 or 1
  pcall(vim.api.nvim_win_set_cursor, state.win, { row, 0 })
end

function M.save_cursor_for_cwd()
  if not state:is_open() then return end
  state.files._cursor_cache = state.files._cursor_cache or {}
  state.files._cursor_cache[vim.fn.getcwd()] = vim.api.nvim_win_get_cursor(state.win)
end

function M.restore_cursor_for_cwd()
  local cache = state.files._cursor_cache
  if cache and cache[vim.fn.getcwd()] then
    pcall(vim.api.nvim_win_set_cursor, state.win, cache[vim.fn.getcwd()])
  else
    focus_root()
  end
end

local function cd_to(path)
  M.save_cursor_for_cwd()
  state.files.reveal_path = nil
  vim.cmd('cd ' .. vim.fn.fnameescape(path))
  focus_root()
end

function M.cd_to_node()
  if not state:is_open() then return end
  local line = vim.api.nvim_win_get_cursor(state.win)[1]
  local item = state.files.display_items[line]
  if not item then return end
  local path
  if item.type == 'dir' or item.type == 'root' then
    path = item.node.abs_path
  elseif item.type == 'file' then
    path = vim.fs.dirname(item.node.abs_path)
  end
  if path then cd_to(path) end
end

function M.cd_parent()
  local cwd = vim.fn.getcwd()
  local parent = vim.fs.dirname(cwd)
  if parent and parent ~= cwd then cd_to(parent) end
end

function M.cd_home()
  cd_to(vim.fn.expand('~'))
end

-- ── refresh ─────────────────────────────────────────────

function M.refresh()
  M.cancel_expand()
  local tabpage = vim.api.nvim_get_current_tabpage()
  state.files.reveal_path = nil
  if state.files.root then
    tree.rescan_node(state.files.root)
  else
    tree.build_root()
  end
  M.render()
  git_status.refresh_for(tabpage, function()
    git_status.render_active(tabpage)
  end)
end

-- Refresh after deleting `deleted_path`. Anchors reveal_path to the parent
-- so dotfile ancestors stay expanded, then moves the cursor to the nearest
-- surviving neighbour (next sibling -> prev sibling -> parent dir).
function M.refresh_after_delete(deleted_path, fallback_paths)
  M.cancel_expand()
  local tabpage = vim.api.nvim_get_current_tabpage()
  local anchor = downgrade_reveal_path(vim.fs.dirname(deleted_path))
  if state.files.root then
    tree.rescan_node(state.files.root)
  else
    tree.build_root()
  end
  state.files.reveal_path = anchor
  M.render({ reveal_path = anchor })

  local function place_cursor()
    if not state:is_open() then return end
    local candidates = {}
    if fallback_paths then
      for _, p in ipairs(fallback_paths) do candidates[#candidates + 1] = p end
    end
    if anchor then candidates[#candidates + 1] = anchor end
    for _, target in ipairs(candidates) do
      for line, item in ipairs(state.files.display_items) do
        if view.item_has_path(item, target) then
          pcall(vim.api.nvim_win_set_cursor, state.win, { line, 0 })
          return
        end
      end
    end
  end

  place_cursor()
  git_status.refresh_for(tabpage, function()
    if vim.api.nvim_get_current_tabpage() ~= tabpage then return end
    if state:is_open() and state.active_tab_idx == tabs.index_of('files') then
      M.render({ reveal_path = state.files.reveal_path })
      place_cursor()
    else
      git_status.render_active(tabpage)
    end
  end)
end

function M.update_git_status_from_stdout(tab_files, stdout)
  git.update_from_stdout(tab_files, stdout)
end

-- ── toggles ─────────────────────────────────────────────

function M.toggle_dotfiles()
  M.cancel_expand()
  local old_line = vim.api.nvim_win_get_cursor(state.win)[1]
  local old_item = state.files.display_items[old_line]
  local old_path = old_item and old_item.node and old_item.node.abs_path

  state.files.hide_dotfiles = not state.files.hide_dotfiles
  state.files.reveal_path = nil
  M.render()

  if old_path then
    for line, item in ipairs(state.files.display_items) do
      if view.item_has_path(item, old_path) then
        pcall(vim.api.nvim_win_set_cursor, state.win, { line, 0 })
        return
      end
    end
  end
  local line_count = vim.api.nvim_buf_line_count(state.buf)
  local target = math.min(old_line, line_count)
  pcall(vim.api.nvim_win_set_cursor, state.win, { math.max(1, target), 0 })
end

function M.toggle_compress_dirs()
  state.files.compress_dirs = not state.files.compress_dirs
  vim.notify('Group empty: ' .. (state.files.compress_dirs and 'on' or 'off'), vim.log.levels.INFO)
  M.render()
end

-- ── git-change navigation ───────────────────────────────

function M.next_git_file()
  if not state:is_open() then return end
  local cwd = vim.fn.getcwd()
  local cur = vim.api.nvim_win_get_cursor(state.win)[1]
  local start = cur + 1
  local cur_item = state.files.display_items[cur]
  if cur_item and cur_item.type == 'dir' and git.is_git_item(cur_item, cwd) and not cur_item.node.expanded then
    start = cur
  end
  for _ = 1, 50 do
    local items = state.files.display_items
    local found_dir = false
    for i = start, #items do
      local item = items[i]
      if git.is_git_item(item, cwd) then
        if item.type == 'file' then
          pcall(vim.api.nvim_win_set_cursor, state.win, { i, 0 })
          return
        else
          tree.ensure_children(item.node)
          item.node.expanded = true
          M.render()
          start = i + 1
          found_dir = true
          break
        end
      end
    end
    if not found_dir then return end
  end
end

function M.prev_git_file()
  if not state:is_open() then return end
  local cwd = vim.fn.getcwd()
  local cur = vim.api.nvim_win_get_cursor(state.win)[1]
  local items = state.files.display_items
  for i = cur - 1, 1, -1 do
    if git.is_git_item(items[i], cwd) then
      pcall(vim.api.nvim_win_set_cursor, state.win, { i, 0 })
      return
    end
  end
end

-- ── collapse all ────────────────────────────────────────

function M.collapse_all()
  M.cancel_expand()
  if state.files.root then
    folds.set_subtree(state.files.root.children, false)
  end
  render_keep_cursor()
end

M.folds = {
  open = M.open_fold,
  close = M.close_node,
  open_recursive = M.open_node_recursive,
  close_subtree = function() source_base.close_subtree(spec, M.render) end,
  expand_all = M.expand_all,
  collapse_all = M.collapse_all,
  cancel = M.cancel_expand,
}

-- ── show file info ──────────────────────────────────────

M.show_file_info = info.show

function M.stop_watchers()
  watcher.release(state.tab())
end

-- ── find_file (reveal) ──────────────────────────────────

-- Reveal anchor: a directory target anchors on itself, a file on its parent.
-- Anchoring a directory on its parent would treat `cwd` itself as out-of-tree.
function M.anchor_dir(path)
  if vim.fn.isdirectory(path) == 1 then return path end
  return vim.fs.dirname(path)
end

local function child_by_name(node, name)
  for _, child in ipairs(node.children or {}) do
    if child.name == name then return child end
  end
end

-- fs_event watchers only cover expanded dirs and stop when the sidebar closes,
-- so a cached children list can miss entries created meanwhile. Rescan once
-- before treating the segment as nonexistent.
local function resolve_child(node, name)
  tree.ensure_children(node)
  local child = child_by_name(node, name)
  if child then return child end
  tree.rescan_node(node)
  return child_by_name(node, name)
end

function M.find_file(filepath)
  if not filepath or filepath == '' or not state.valid_cwd() then return end
  M.cancel_expand()

  local inside
  filepath, inside = locate_path(filepath)
  if not inside then
    vim.cmd('cd ' .. vim.fn.fnameescape(M.anchor_dir(filepath)))
    state.files.root = nil
  end

  ensure_root()

  local rel_parts = vim.split(tree.rel_to_cwd(filepath), '/', { trimempty = true })
  local node = state.files.root
  for i = 1, #rel_parts do
    node.expanded = true
    local next_node = resolve_child(node, rel_parts[i])
    if not next_node then break end
    node = next_node
  end
  -- When the reveal target itself is a directory, expand it so its contents show.
  if node.type == 'directory' then
    tree.ensure_children(node)
    node.expanded = true
  end

  state.files.reveal_path = filepath
  M.render({ reveal_path = filepath })

  for line, item in ipairs(state.files.display_items) do
    if view.item_has_path(item, filepath) then
      pcall(vim.api.nvim_win_set_cursor, state.win, { line, 0 })
      return
    end
  end
  vim.notify(
    string.format('[sidebar] find_file failed\n  filepath: %s\n  cwd: %s\n  items: %d',
      filepath, vim.fn.getcwd(), #state.files.display_items),
    vim.log.levels.DEBUG)
end

-- ── keymaps ─────────────────────────────────────────────

function M.keymaps()
  local nav = require('lu5je0.ext.sidebar.actions.navigation')
  local file_ops = require('lu5je0.ext.sidebar.actions.file_ops')

  return {
    { 'l', M.open_node, desc = 'Open node' },
    { '<cr>', M.open_node, desc = 'Open node' },
    { 'u', M.cd_parent, desc = 'Navigate up' },
    { 'h', M.close_node, desc = 'Close node' },
    { '-', M.cd_parent, desc = 'Navigate up' },
    { '<bs>', M.cd_parent, desc = 'Navigate up' },
    { 'cd', M.cd_to_node, desc = 'CD to node' },
    { 'H', M.cd_home, desc = 'CD home' },
    { '<c-o>', nav.back, desc = 'Back' },
    { '<c-i>', nav.forward, desc = 'Forward' },
    { 'I', M.toggle_dotfiles, desc = 'Toggle dotfiles' },
    { 'gC', M.toggle_compress_dirs, desc = 'Toggle group empty' },
    { 'r', M.refresh, desc = 'Refresh' },
    { 'ma', file_ops.create_file, desc = 'Create file' },
    { 'mk', file_ops.create_dir, desc = 'Create directory' },
    { 'mv', file_ops.rename, desc = 'Rename' },
    { 'mm', file_ops.toggle_selection, desc = 'Toggle selection' },
    { 'mm', function() file_ops.toggle_selection(true) end, mode = 'x', desc = 'Toggle selection (visual)' },
    { 'U', file_ops.clear_selection, desc = 'Clear selection' },
    { 'D', file_ops.delete, desc = 'Delete selection or current item' },
    { 'D', file_ops.delete_visual, mode = 'x', desc = 'Delete (visual)' },
    { 'dd', file_ops.cut, desc = 'Cut selection or current item' },
    { 'yy', file_ops.copy, desc = 'Copy selection or current item' },
    { 'd', file_ops.cut_visual, mode = 'x', desc = 'Cut (visual)' },
    { 'y', file_ops.copy_visual, mode = 'x', desc = 'Copy (visual)' },
    { 'p', file_ops.paste, desc = 'Paste' },
    { 'yn', file_ops.copy_name, desc = 'Copy name' },
    { 'yp', file_ops.copy_absolute_path, desc = 'Copy absolute path' },
    { 'yP', file_ops.copy_relative_path, desc = 'Copy relative path' },
    { 'K', M.show_file_info, desc = 'File info' },
    { 'gx', file_ops.system_open, desc = 'System open' },
    { ']g', M.next_git_file, desc = 'Next git change' },
    { '[g', M.prev_git_file, desc = 'Prev git change' },
    { ']c', M.next_git_file, desc = 'Next git change (same as ]g)' },
    { '[c', M.prev_git_file, desc = 'Prev git change (same as [g)' },
    { 'f', open_filter, desc = 'Filter' },
    { 'F', function() apply_filter(state.files, '') end, desc = 'Clear filter' },
    { 'o', function()
      local item = state.files.display_items[vim.api.nvim_win_get_cursor(state.win)[1]]
      if not item or not item.node then return end
      require('lu5je0.ext.sidebar.sources.files.fs-edit').open(item.node)
    end, desc = 'Tree edit' },
    { 't', file_ops.open_terminal, desc = 'Open terminal' },
  }
end

-- ── test-suite hooks (stable underscored names) ─────────

M._build_git_status_map = git.build_status_map
M._git_status_to_glyph = git.status_to_glyph

return M
