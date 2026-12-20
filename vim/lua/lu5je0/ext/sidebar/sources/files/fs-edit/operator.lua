local fmt = require('lu5je0.ext.sidebar.sources.files.fs-edit.format')

local M = {}

local visual = { char = 'v', line = 'V', block = vim.keycode('<C-v>') }

-- g@ resolves counts, text objects and user-defined motions before editing.
-- Its marks are inclusive byte positions; keep linewise IDs for dd and yy+p.
local function select_range(op, kind)
  local first = vim.api.nvim_buf_get_mark(0, '[')
  local last = vim.api.nvim_buf_get_mark(0, ']')
  local line = vim.fn.getline(first[1])
  local _, name = fmt.id_span(line)
  if op == 'c' and kind == 'line' and first[1] == last[1] and name then
    first[2], last[2] = name - 1, #line - 1
    kind = 'char'
  end
  if kind ~= 'line' then
    -- A character range spanning rows would join distinct file identities.
    if first[1] ~= last[1] then
      return false
    end
    first[2] = math.max(first[2], (name or 1) - 1)
    if first[2] > last[2] or first[2] >= #line then
      -- An empty change at the left edge inserts before the first character.
      -- If only the concealed prefix remains, append after its final space.
      vim.api.nvim_win_set_cursor(0, first)
      return false, first[2] >= #line and 'a' or 'i'
    end
  end
  vim.api.nvim_win_set_cursor(0, first)
  vim.cmd.normal { args = { visual[kind] }, bang = true }
  vim.api.nvim_win_set_cursor(0, last)
  return true
end

function M.attach(buf)
  local previous, active, pending

  local function apply(kind)
    local initial = pending ~= nil
    active = pending or active
    pending = nil
    local keys = '"' .. vim.v.register .. active
    local selected, insert = select_range(active, kind)
    if not selected then
      if active == 'c' and initial and insert then
        vim.api.nvim_feedkeys(insert, 'in', false)
      elseif active == 'c' and not vim.v.cascading then
        -- Abort the queued dot-repeat so its replacement text cannot run as commands.
        vim.api.nvim_echo({ { 'No filename text to change' } }, true, { err = true })
      end
      return
    end
    if active == 'c' then
      -- :normal ends Insert mode. Queue c once, so the typed text, dot-repeat
      -- and native multicursor replay all use the same visual change.
      if initial then
        vim.api.nvim_feedkeys(keys, 'in', false)
      end
    else
      vim.cmd.normal { args = { keys }, bang = true }
    end
  end

  for _, op in ipairs { 'd', 'c', 'y' } do
    vim.keymap.set('n', op, function()
      if vim.go.operatorfunc ~= apply then
        active = nil
        previous = vim.go.operatorfunc
        vim.go.operatorfunc = apply
      end
      pending = op
      return 'g@'
    end, { buffer = buf, nowait = true, expr = true })

    -- Doubling an operator selects whole lines, including d2d, c2c and y2y.
    vim.keymap.set('o', op, function()
      return vim.v.operator == 'g@' and pending == op and '_' or op
    end, { buffer = buf, nowait = true, expr = true })
  end
  vim.keymap.set('n', 'X', 'dh', { buffer = buf, nowait = true, remap = true })

  -- Esc and failed motions never call apply. Keep the previous repeat target.
  vim.api.nvim_create_autocmd('CmdAtom', {
    buffer = buf,
    callback = function()
      if pending then
        pending = nil
        if not active and vim.go.operatorfunc == apply then
          vim.go.operatorfunc = previous
        end
      end
    end,
  })

  -- operatorfunc is global. Keep it for dot-repeat only while in this buffer.
  vim.api.nvim_create_autocmd('BufLeave', {
    buffer = buf,
    callback = function()
      if vim.go.operatorfunc == apply then
        vim.go.operatorfunc = previous
      end
      pending = nil
    end,
  })
end

return M
