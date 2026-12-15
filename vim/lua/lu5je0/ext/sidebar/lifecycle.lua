-- Source hooks: enter(ctx, opts), leave(ctx), locate(ctx, target), dispose(ctx).
-- Hooks are optional; enter falls back to render. ctx owns one source visit
-- within a Neovim tabpage; leave invalidates it before releasing resources.
local state = require('lu5je0.ext.sidebar.state')
local config = require('lu5je0.ext.sidebar.config')

local M = {}

function M.source(idx, loaded_only)
  local tab = config.tabs[idx]
  if not tab then
    return
  end
  local name = 'lu5je0.ext.sidebar.sources.' .. tab.id
  if loaded_only then
    return package.loaded[name]
  end
  return require(name)
end

-- Capture ownership at the synchronous entry point, before scheduling work.
function M.capture(ts)
  ts = ts or state.tab()
  return { state = ts, tabpage = ts.tabpage, idx = ts.active_tab_idx, generation = ts.source_generation }
end

function M.is_current(ctx)
  local ts = ctx.state
  return not ts.disposed
    and vim.api.nvim_tabpage_is_valid(ctx.tabpage)
    and vim.api.nvim_get_current_tabpage() == ctx.tabpage
    and ts.source_generation == ctx.generation
    and ts.active_tab_idx == ctx.idx
    and ts.win ~= nil
    and vim.api.nvim_win_is_valid(ts.win)
end

function M.directory_changed(ts, cwd)
  ts.files.git_root, ts.files.git_status_map, ts.files.reveal_path = nil, {}, nil
  require('lu5je0.ext.sidebar.actions.diff_preview').invalidate_short_head_cache()
  local parser = require('lu5je0.ext.sidebar.sources.git_changes.parser')
  parser.invalidate_root_cache()
  local root = cwd and parser.git_root()
  local changes = ts.git_changes
  if not cwd or changes._last_git_root ~= root then
    changes._last_git_root = root
    changes.sections, changes._stash_entries = {}, nil
    changes.stash_folds.expand_dirs = nil
    changes._expanded, changes._dir_states = nil, nil
  end
  for idx in ipairs(config.tabs) do
    local source = M.source(idx, true)
    if source and source.on_directory_changed then source.on_directory_changed(ts, cwd) end
  end
end

-- Directory removal does not fire DirChanged. Retire the old visit and
-- its work before showing the placeholder, leaving unrelated sources live.
function M.missing_directory(ts)
  local tab = config.tabs[ts.active_tab_idx]
  if not ts.cwd_missing then
    ts.cwd_missing = true
    if tab.requires_cwd then M.leave(ts) end
    require('lu5je0.ext.sidebar.watcher').release(ts)
    ts.files.root = nil
    M.directory_changed(ts, nil)
    require('lu5je0.ext.sidebar.git_status').invalidate(ts)
  end
  if tab.requires_cwd and ts.tabpage == vim.api.nvim_get_current_tabpage() and state:is_open() then
    ts[tab.id].display_items = {}
    require('lu5je0.ext.sidebar.view').flush({ '  Directory not found' }, {}, {})
  end
end

-- Ensure the source is ready; focus/open_tab can re-enter the same visit.
-- Hooks must tolerate repeated calls with the same ctx until leave.
function M.enter(ts, opts)
  ts = ts or state.tab()
  if config.tabs[ts.active_tab_idx].requires_cwd and not state.valid_cwd() then
    M.missing_directory(ts)
    return
  end
  local ctx = ts.source_context
  if not ctx then
    ctx = M.capture(ts)
    ts.source_context = ctx
  end
  local source = M.source(ctx.idx)
  if source.enter then
    source.enter(ctx, opts or {})
  elseif source.render then
    source.render()
  end
  return ctx
end

function M.locate(ts, target)
  if ts.cwd_missing and config.tabs[ts.active_tab_idx].requires_cwd then return end
  local source = M.source(ts.active_tab_idx)
  if source.locate then
    source.locate(M.capture(ts), target)
  end
end

-- Invalidate callbacks first, then release preview UI and source-owned work.
function M.leave(ts)
  ts = ts or state.tab()
  local ctx = ts.source_context
  ts.source_context = nil
  ts.source_generation = ts.source_generation + 1
  require('lu5je0.ext.sidebar.actions.preview').stop_for(ts)
  local source = ctx and M.source(ctx.idx, true)
  if source and source.leave then
    source.leave(ctx)
  end
end

-- Finalize a successful close (WinClosed or the window.close fallback).
function M.close(ts)
  ts = ts or state.tab()
  ts.win = nil
  M.leave(ts)
  require('lu5je0.ext.sidebar.watcher').release(ts)
  require('lu5je0.ext.sidebar.git_status').release(ts)
  require('lu5je0.ext.sidebar.tabs').reset_transient(ts)
end

function M.dispose(ts)
  if ts.disposed then
    return
  end
  M.close(ts)
  ts.disposed = true
  for idx in ipairs(config.tabs) do
    local source = M.source(idx, true)
    if source and source.dispose then
      local ctx = M.capture(ts)
      ctx.idx = idx
      source.dispose(ctx)
    end
  end
end

return M
