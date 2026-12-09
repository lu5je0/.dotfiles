local state = require('lu5je0.ext.sidebar.state')
local lifecycle = require('lu5je0.ext.sidebar.lifecycle')
local config = require('lu5je0.ext.sidebar.config')
local ui = require('lu5je0.core.ui')
local image_preview = require('lu5je0.core.image-preview')
local diff_preview = require('lu5je0.ext.sidebar.actions.diff_preview')
local text_preview = require('lu5je0.ext.sidebar.actions.text_preview')

local M = {}

local function get_preview_item(ctx, source, line)
  local item = ctx.state[config.tabs[ctx.idx].id].display_items[line]
  if source.preview_item then
    return source.preview_item(item, ctx)
  end
  if item and item.node and item.node.type ~= 'directory' then
    return item
  end
end

local function nearby_images(ctx, path)
  local p = ctx.state.preview
  if not p.follow and not (vim.env.SSH_CONNECTION and image_preview.can_preload(path)) then return end
  local items = ctx.state[config.tabs[ctx.idx].id].display_items
  local paths = {}
  for _, step in ipairs(p.follow and { -1, 1 } or { 1 }) do
    local row = p.line + step
    while items[row] do
      local node = items[row].node
      if node and node.type ~= 'directory' and node.abs_path and image_preview.can_preload(node.abs_path) then
        paths[#paths + 1] = node.abs_path
        break
      end
      row = row + step
    end
  end
  return paths
end

local function unwatch_position(p)
  if p.autocmd then
    pcall(vim.api.nvim_del_autocmd, p.autocmd)
    p.autocmd = nil
  end
  if p.leave_autocmd then
    pcall(vim.api.nvim_del_autocmd, p.leave_autocmd)
    p.leave_autocmd = nil
  end
end

local function clear_preview(p)
  p.generation = p.generation + 1
  p.active = false
  p.line = nil
  p.follow = false
  p.type = nil
  unwatch_position(p)
end

function M.stop_for(ts)
  local p = ts.preview
  local kind = p.type
  clear_preview(p)
  diff_preview.close(ts)
  text_preview.close(ts)
  if kind == 'file' and ts == state.tab() then
    ui.close_current_popup()
  end
end

function M.stop()
  M.stop_for(state.tab())
end

local function show_preview(ctx, item, kind)
  local ts = ctx.state
  local p = ts.preview
  local previous = p.type
  local generation = p.generation
  local function on_close()
    if p.generation == generation then
      clear_preview(p)
    end
  end

  if previous == 'text' and kind ~= 'text' then
    text_preview.close(ts)
  end
  if previous == 'diff' and kind ~= 'diff' then
    diff_preview.close(ts)
  end
  if previous == 'file' and kind == 'text' then
    ui.close_current_popup()
  end

  p.type = kind
  if kind == 'text' then
    text_preview.show(item, on_close, ts)
  elseif kind == 'diff' then
    diff_preview.show(item, function(new_type)
      if p.generation ~= generation then
        return
      end
      if new_type then
        p.type = new_type
      else
        on_close()
      end
    end)
  else
    local path = item.node.abs_path
    ui.preview(path, on_close, config.preview, nearby_images(ctx, path), not p.follow)
  end
end

local function preview_target(ctx, line)
  local source = lifecycle.source(ctx.idx)
  local item = get_preview_item(ctx, source, line)
  if not item then
    return
  end
  local kind = item.preview_kind or source.preview_kind
  if kind == 'file' and vim.fn.filereadable(item.node.abs_path or '') ~= 1 then
    return
  end
  return item, kind
end

local function preview_window(ts)
  local p, d = ts.preview, ts.diff_preview
  if p.type == 'file' then
    return ui.current_popup and ui.current_popup.winid
  end
  return p.text_win or d.win_single or d.win_left or d.win_right
end

local function is_preview_window(ts, win)
  local d = ts.diff_preview
  return win == preview_window(ts) or win == d.win_left or win == d.win_right
end

local function watch_position(ctx)
  local ts = ctx.state
  local p = ts.preview
  local generation = p.generation
  p.autocmd = vim.api.nvim_create_autocmd('CursorMoved', {
    group = 'sidebar',
    buffer = ts.buf,
    callback = function()
      if vim.api.nvim_get_current_win() ~= ts.win then
        return
      end
      local line = vim.api.nvim_win_get_cursor(ts.win)[1]
      if line == p.line then
        return
      end
      if not p.follow then
        M.stop_for(ts)
        return
      end
      p.line = line
      local item, kind = preview_target(ctx, line)
      if item then
        show_preview(ctx, item, kind)
      end
    end,
  })
  p.leave_autocmd = vim.api.nvim_create_autocmd({ 'BufLeave', 'WinLeave' }, {
    group = 'sidebar',
    callback = function()
      local from = vim.api.nvim_get_current_win()
      if from ~= ts.win and not is_preview_window(ts, from) then
        return
      end
      vim.schedule(function()
        if p.generation ~= generation or not lifecycle.is_current(ctx) then
          return
        end
        local win = vim.api.nvim_get_current_win()
        if is_preview_window(ts, win) then
          return
        end
        if win ~= ts.win or vim.api.nvim_get_current_buf() ~= ts.buf then
          M.stop_for(ts)
        end
      end)
    end,
  })
end

local function focus_preview(ts)
  local win = preview_window(ts)
  if win and vim.api.nvim_win_is_valid(win) then
    vim.api.nvim_set_current_win(win)
    return true
  end
end

local function toggle(follow, enter)
  if not state:is_open() or vim.api.nvim_get_current_win() ~= state.win then
    return
  end
  local ctx = lifecycle.capture()
  local p = ctx.state.preview
  local line = vim.api.nvim_win_get_cursor(ctx.state.win)[1]

  if p.active and p.line == line then
    if follow and not p.follow then
      p.follow = true
      if p.type == 'file' then
        local item, kind = preview_target(ctx, line)
        if kind == 'file' then show_preview(ctx, item, kind) end
      end
    elseif follow or (not focus_preview(ctx.state) and not enter) then
      M.stop_for(ctx.state)
    end
    return
  end

  local item, kind = preview_target(ctx, line)
  if not item then
    return
  end

  if p.active then
    M.stop_for(ctx.state)
  end
  p.active, p.line, p.follow = true, line, follow
  show_preview(ctx, item, kind)
  if p.active then
    watch_position(ctx)
    if enter then
      focus_preview(ctx.state)
    end
  end
end

function M.is_active()
  return state.preview.active
end

function M.toggle()
  toggle(false)
end

function M.toggle_follow()
  toggle(true)
end

function M.enter()
  toggle(false, true)
end

function M.refresh()
  diff_preview.refresh()
end

function M.toggle_diff_mode()
  local next_mode = diff_preview.toggle_mode()
  vim.notify('Diff mode: ' .. next_mode, vim.log.levels.INFO)
  M.refresh()
end

function M.toggle_changes_only()
  local changes_only = diff_preview.toggle_changes_only()
  vim.notify('Changes only: ' .. (changes_only and 'on' or 'off'), vim.log.levels.INFO)
  M.refresh()
end

return M
