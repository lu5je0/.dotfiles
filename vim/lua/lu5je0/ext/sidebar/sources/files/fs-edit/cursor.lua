local fmt = require('lu5je0.ext.sidebar.sources.files.fs-edit.format')

local M = {}

local cursor_ns = vim.api.nvim_create_namespace('nvim.multicursor')
local visual_cursor_ns = vim.api.nvim_create_namespace('nvim.multicursor.cursor')
local input_ns = vim.api.nvim_create_namespace('fs_edit_cursor')

local function name_start_col(line, allow_indent)
  local _, after_id = fmt.id_span(line)
  if after_id then
    return after_id - 1
  end
  if allow_indent then
    return 0
  end
  local _, name = fmt.parse_line(line)
  return #line - #name
end

-- Insert keys replay at every cursor. Never delete more than the shortest
-- editable prefix, even if the primary cursor is on a longer filename.
local function backspace_key(buf, key)
  local limit = math.huge
  local function check(row, col)
    local line = vim.fn.getline(row)
    local _, name = fmt.id_span(line)
    if not name then
      return
    end
    local before = line:sub(name, col)
    if key == '<C-w>' and not before:find('%S') then
      limit = 0
    end
    limit = math.min(limit, vim.fn.strchars(before, 1))
  end
  check(unpack(vim.api.nvim_win_get_cursor(0)))
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, cursor_ns, 0, -1, {})) do
    check(mark[2] + 1, mark[3])
  end
  if limit == 0 then
    return ''
  end
  if key == '<C-u>' and limit < math.huge then
    return ('<BS>'):rep(limit)
  end
  return key
end

local function vertical_move(buf, dir)
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]
  local offset = col - name_start_col(line or '')

  vim.cmd('normal! ' .. vim.v.count1 .. dir)

  local new_row = vim.api.nvim_win_get_cursor(0)[1]
  local new_line = vim.api.nvim_buf_get_lines(buf, new_row - 1, new_row, false)[1]
  if not new_line then
    return
  end
  local ns = name_start_col(new_line)
  local tgt = ns + math.max(0, offset)
  local max_col = math.max(0, #new_line - 1)
  if tgt > max_col then
    tgt = max_col
  end
  vim.api.nvim_win_set_cursor(0, { new_row, tgt })
end

function M.attach(buf)
  local function snap_to_name_start(ev)
    if vim.api.nvim_get_current_buf() ~= buf then
      return
    end
    local mode = vim.fn.mode()
    if not mode:match('^[nivV\22R]') then
      return
    end
    local visual = mode:match('^[vV\22]')
    if vim.v.cascading and not visual then
      return
    end
    -- A mapping can pass through column zero before its final motion.
    if ev and ev.event == 'CursorMoved' and vim.fn.state('m') ~= '' then
      return
    end
    local function boundary(row)
      local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
      return line and name_start_col(line, mode ~= 'n') or 0
    end
    local row, col = unpack(vim.api.nvim_win_get_cursor(0))
    local start = boundary(row - 1)
    if col < start then
      vim.api.nvim_win_set_cursor(0, { row, start })
    end

    -- During replay the window cursor is the active endpoint. Outside replay
    -- clamp the preview endpoints, leaving the actual selection anchors alone.
    if vim.v.cascading then
      return
    end
    local ns = visual and visual_cursor_ns or cursor_ns
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})) do
      local target = boundary(mark[2])
      if mark[3] < target then
        vim.api.nvim_buf_set_extmark(buf, ns, mark[2], target, { id = mark[1] })
      end
    end
  end

  vim.api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI', 'ModeChanged' }, {
    buffer = buf,
    callback = snap_to_name_start,
  })

  -- CursorMoved can be skipped between queued keys, e.g. hrZ at the start of a name.
  local function watch_input()
    snap_to_name_start()
    vim.on_key(function(_, typed)
      if typed ~= '' or vim.v.cascading then
        snap_to_name_start()
      end
    end, input_ns)
  end
  vim.api.nvim_create_autocmd('BufEnter', { buffer = buf, callback = watch_input })
  vim.api.nvim_create_autocmd('BufLeave', {
    buffer = buf,
    callback = function()
      vim.on_key(nil, input_ns)
    end,
  })
  watch_input()

  for _, key in ipairs { '<BS>', '<C-h>', '<C-w>', '<C-u>' } do
    -- Let pending inserted text reach the buffer before evaluating the boundary.
    local plug = '<Plug>(fs-edit-' .. key:sub(2, -2) .. ')'
    vim.keymap.set('i', key, '<Ignore>' .. plug, { buffer = buf, nowait = true })
    vim.keymap.set('i', plug, function()
      return backspace_key(buf, key)
    end, { buffer = buf, nowait = true, expr = true })
  end

  vim.keymap.set('n', 'j', function()
    vertical_move(buf, 'j')
  end, { buffer = buf, nowait = true })
  vim.keymap.set('n', 'k', function()
    vertical_move(buf, 'k')
  end, { buffer = buf, nowait = true })
  vim.keymap.set('n', 'J', '<nop>', { buffer = buf, nowait = true })
  vim.keymap.set('n', 'gJ', '<nop>', { buffer = buf, nowait = true })
end

return M
