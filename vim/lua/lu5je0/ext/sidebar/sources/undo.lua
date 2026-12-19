local api = vim.api
local config = require('lu5je0.ext.sidebar.config')
local sidebar_highlights = require('lu5je0.ext.sidebar.highlights')
local lifecycle = require('lu5je0.ext.sidebar.lifecycle')
local render = require('lu5je0.ext.sidebar.render')
local source_base = require('lu5je0.ext.sidebar.source_base')
local state = require('lu5je0.ext.sidebar.state')
local view = require('lu5je0.ext.sidebar.view')

local M = { preview_kind = 'diff' }
local spec = { id = 'undo' }

local function editor_buffer(ts, win)
  if not win or win == ts.win or not api.nvim_win_is_valid(win) or api.nvim_win_get_tabpage(win) ~= ts.tabpage then
    return
  end
  local buf = api.nvim_win_get_buf(win)
  if api.nvim_win_get_config(win).relative == '' and vim.bo[buf].buftype == '' and vim.bo[buf].buflisted then
    return buf
  end
end

local function target(ts, preferred)
  local win = preferred or api.nvim_get_current_win()
  local buf = editor_buffer(ts, win)
  if buf then
    return win, buf
  end
  win = ts.undo.target_win
  buf = editor_buffer(ts, win)
  if buf then
    return win, buf
  end
  for _, candidate in ipairs(api.nvim_tabpage_list_wins(ts.tabpage)) do
    buf = editor_buffer(ts, candidate)
    if buf then
      return candidate, buf
    end
  end
end

local function build_nodes(entries)
  local nodes = { { hash = '0', name = '0', seq = 0 } }
  local function add(branch, parent)
    for _, entry in ipairs(branch) do
      -- The alternate and the main continuation share the preceding entry.
      if entry.alt then
        add(entry.alt, parent)
      end
      local id = tostring(entry.seq)
      nodes[#nodes + 1] = {
        hash = id,
        name = id,
        parents = tostring(parent),
        seq = entry.seq,
        time = entry.time,
        save = entry.save,
      }
      parent = entry.seq
    end
  end
  add(entries, 0)
  table.sort(nodes, function(a, b)
    return a.seq > b.seq
  end)
  local graph = require('lu5je0.ext.sidebar.sources.history.tig').build(nodes)
  for i, node in ipairs(nodes) do
    node.graph = graph[i]
  end
  return nodes
end

local function age(timestamp, now)
  if not timestamp or timestamp == 0 then
    return 'Original'
  end
  local seconds = math.max(0, now - timestamp)
  local unit, divisor = 'second', 1
  if seconds >= 86400 then
    unit, divisor = 'day', 86400
  elseif seconds >= 3600 then
    unit, divisor = 'hour', 3600
  elseif seconds >= 60 then
    unit, divisor = 'minute', 60
  end
  local value = math.floor(seconds / divisor)
  return ('%d %s%s ago'):format(value, unit, value == 1 and '' or 's')
end

function spec.build(undo)
  local name = undo.target_buf and api.nvim_buf_get_name(undo.target_buf) or ''
  local title = undo.target_buf and (name ~= '' and vim.fs.basename(name) or '[No Name]') or 'No editor buffer'
  local prefix, highlights = '  ', {}
  if undo.target_buf then
    local icon, hl = render.get_file_icon(title)
    if icon ~= '' then
      highlights[1] = { line = 0, hl = hl, col_start = #prefix, col_end = #prefix + #icon }
      prefix = prefix .. icon .. ' '
    end
  end
  highlights[#highlights + 1] = { line = 0, hl = 'Title', col_start = #prefix, col_end = -1 }
  local header = { lines = { prefix .. title }, items = { {} }, highlights = highlights }
  local now = os.time()
  for _, node in ipairs(undo.nodes) do
    node.age = '(' .. age(node.time, now) .. ')'
  end
  return undo.nodes, header
end

function spec.render_opts(undo)
  local info = vim.fn.getwininfo(state.win)[1]
  return {
    name_width = info and (info.width - info.textoff),
    get_file_icon = function(node)
      return node.graph.text, 'SidebarHistoryGraphCommit'
    end,
    file_suffix = function(node)
      local last_saved = node.save == undo.tree.save_last
      local mark = last_saved and 'S' or (node.save and 's' or ' ')
      local hl = node.save and (last_saved and 'SidebarUndoLastSaved' or 'SidebarUndoSaved')
      return node.age .. ' ' .. mark, { { node.age, 'SidebarUndoTime' }, { ' ' }, { mark, hl } }
    end,
  }
end

function spec.decorate(undo, _, items, highlights)
  local extra = {}
  for _, span in ipairs(highlights) do
    if span.hl == 'SidebarHistoryGraphCommit' then
      local node = items[span.line + 1].node
      sidebar_highlights.append_graph_spans(extra, node.graph, span.line, span.col_start)
      if node.seq == undo.tree.seq_cur then
        extra[#extra + 1] = { line = span.line, col_start = span.col_end + 1, col_end = -1, hl = 'SidebarUndoCurrent' }
      end
      span.col_end = span.col_start
    end
  end
  vim.list_extend(highlights, extra)
end

local function refresh(ctx, preferred, opts)
  opts = opts or {}
  local ts = ctx.state
  local undo = ts.undo
  local win, buf = target(ts, preferred)
  local previous = undo.tree
  local tree = buf and vim.fn.undotree(buf)
  local same_buffer = buf == undo.target_buf
  undo.target_win, undo.target_buf = win, buf
  if same_buffer and not opts.force and vim.deep_equal(tree, previous) then
    return
  end
  local item = same_buffer and not opts.follow_current and view.current_item(undo.display_items)
  local selected = item and item.node and item.node.seq
  if not same_buffer then
    ts.tab_cursors[ctx.idx] = nil
    require('lu5je0.ext.sidebar.actions.preview').stop_for(ts)
  end
  if not same_buffer or not vim.deep_equal(tree and tree.entries, previous and previous.entries) then
    undo.nodes = tree and build_nodes(tree.entries) or {}
  end
  undo.tree = tree
  source_base.render(spec)
  local seq = tree and tree.seq_cur
  if selected and previous and selected ~= previous.seq_cur then
    seq = selected
  end
  for row, entry in ipairs(undo.display_items) do
    if entry.node and entry.node.seq == seq then
      api.nvim_win_set_cursor(ts.win, { row, 0 })
      return
    end
  end
end

function M.enter(ctx, opts)
  refresh(ctx, opts.source_win, { force = true })
end

function M.render()
  M.enter(lifecycle.capture(), {})
end
M.on_resize = M.render

function M.queue_refresh(ctx, win)
  local undo = ctx.state.undo
  if win and not editor_buffer(ctx.state, win) then
    return
  end
  if undo.pending then
    undo.pending.win = win
    return
  end
  local request = { win = win }
  undo.pending = request
  vim.schedule(function()
    if undo.pending == request then
      undo.pending = nil
      if lifecycle.is_current(ctx) then
        refresh(ctx, request.win)
      end
    end
  end)
end

function M.leave(ctx)
  ctx.state.undo.pending = nil
end

local function change_state(command, args)
  local ctx = lifecycle.capture()
  local undo = ctx.state.undo
  local buf = editor_buffer(ctx.state, undo.target_win)
  if not buf or buf ~= undo.target_buf or not vim.bo[buf].modifiable then
    return
  end
  require('lu5je0.ext.sidebar.actions.preview').stop()
  local ok, error_message = pcall(api.nvim_win_call, undo.target_win, function()
    vim.cmd[command] { args = args, mods = { silent = true } }
  end)
  if not ok then
    vim.notify(error_message, vim.log.levels.WARN)
  end
  if lifecycle.is_current(ctx) then
    refresh(ctx, undo.target_win, { force = true, follow_current = true })
  end
end

local function restore()
  local item = view.current_item(state.undo.display_items)
  if item and item.node then
    change_state('undo', { tostring(item.node.seq) })
  end
end

local function undo_pair(buf, parent, seq)
  local size_limit = 'Buffer exceeds the diff preview size limit'
  if api.nvim_buf_get_offset(buf, api.nvim_buf_line_count(buf)) > config.diff_max_bytes then
    return nil, size_limit
  end
  local scratch = api.nvim_create_buf(false, true)
  local file = vim.fn.tempname()
  local mods = { silent = true, noautocmd = true }
  local ok, pair = pcall(function()
    api.nvim_buf_call(buf, function()
      vim.cmd.wundo { args = { file }, mods = mods }
    end)
    api.nvim_buf_set_lines(scratch, 0, -1, false, api.nvim_buf_get_lines(buf, 0, -1, false))
    return api.nvim_buf_call(scratch, function()
      vim.cmd.rundo { args = { file }, mods = mods }
      local function read_state(revision)
        vim.cmd.undo { args = { tostring(revision) }, mods = mods }
        if api.nvim_buf_get_offset(scratch, api.nvim_buf_line_count(scratch)) > config.diff_max_bytes then
          error(size_limit, 0)
        end
        return api.nvim_buf_get_lines(scratch, 0, -1, false)
      end
      local before = read_state(parent)
      return { left = before, right = read_state(seq) }
    end)
  end)
  vim.uv.fs_unlink(file)
  api.nvim_buf_delete(scratch, { force = true })
  if ok then
    return pair
  end
  return nil, tostring(pair)
end

function M.preview_item(item, ctx)
  local undo = ctx.state.undo
  local buf = editor_buffer(ctx.state, undo.target_win)
  if not item or not item.node or not buf or buf ~= undo.target_buf then
    return
  end
  local node = item.node
  local parent = tonumber(node.parents)
  if not parent then
    return
  end
  local title = 'Undo #' .. node.seq
  local pair, failure = undo_pair(buf, parent, node.seq)
  if not pair then
    return { preview_kind = 'text', title = title, lines = { failure } }
  end
  local name = api.nvim_buf_get_name(buf)
  return {
    node = { abs_path = name },
    diff_targets = {
      left = { kind = 'lines', lines = pair.left },
      right = { kind = 'lines', lines = pair.right },
      left_title = ' Parent #' .. parent .. ' ',
      right_title = ' ' .. title .. ' ',
    },
  }
end

M.file_keys = { '<leader>fe', '<leader>gs' }

function M.keymaps()
  local preview = require('lu5je0.ext.sidebar.actions.preview')
  return {
    { '<cr>', restore, desc = 'Switch to undo state' },
    { 'l', restore, desc = 'Switch to undo state' },
    { 'd', preview.toggle_diff_mode, desc = 'Toggle diff mode (single/dual)' },
    { 'c', preview.toggle_changes_only, desc = 'Toggle changes-only' },
    {
      'J',
      function()
        change_state('earlier')
      end,
      desc = 'Previous undo state',
    },
    {
      'K',
      function()
        change_state('later')
      end,
      desc = 'Next undo state',
    },
    { 'r', M.render, desc = 'Refresh' },
  }
end

return M
