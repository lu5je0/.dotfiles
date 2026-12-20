local M = {}

-- 0.13 的 screenpos() 把 fs-edit 用 syntax conceal 隐藏的 ID 也算进了屏幕列。
local function screenpos(win, row, col)
  local pos = vim.fn.screenpos(win, row, col)
  local buf = vim.api.nvim_win_get_buf(win)
  if vim.bo[buf].filetype ~= 'fs_edit' or vim.wo[win].conceallevel ~= 3 then
    return pos
  end
  local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]
  local first, name = require('lu5je0.ext.sidebar.sources.files.fs-edit.format').id_span(line)
  if not first or col < name then
    return pos
  end

  -- 横向滚动可能已经卷走了部分 ID。图标和缩进仍占屏幕列。
  local start = vim.fn.screenpos(win, row, name)
  local left = vim.fn.screenpos(win, row, 1)
  if start.row == 0 or start.row ~= left.row or start.col <= left.col then
    return pos
  end
  local hidden = math.min(name - first, start.col - left.col)
  if pos.row == start.row then
    pos.col = pos.col - hidden
  elseif pos.row == 0 and not vim.wo[win].wrap then
    -- 未扣掉 ID 时，靠近右边界的字符可能被 screenpos() 判为窗口外。
    local x = start.col - hidden + vim.fn.strdisplaywidth(line:sub(name, col - 1))
    if x <= vim.api.nvim_win_get_position(win)[2] + vim.api.nvim_win_get_width(win) then
      pos.row, pos.col = start.row, x
    end
  end
  return pos
end

local function upvalue(fn, key)
  for i = 1, debug.getinfo(fn, 'u').nups do
    local name, value = debug.getupvalue(fn, i)
    if name == key then
      return value
    end
  end
end

function M.setup(mc)
  -- 只替换原生 Kitty coords() 内的 screenpos，保留全局 API 和协议协商、发送逻辑。
  local coords = mc.enable
  for _, key in ipairs { 'display_end', 'refresh', 'coords' } do
    coords = upvalue(coords, key)
    if type(coords) ~= 'function' then
      return
    end
  end
  local fn = setmetatable({ screenpos = screenpos }, { __index = vim.fn })
  local proxy = setmetatable({ fn = fn }, { __index = vim })
  setfenv(coords, setmetatable({ vim = proxy }, { __index = getfenv(coords) }))
end

return M
