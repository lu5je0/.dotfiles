local api = vim.api
local M = {}

local function clip(text, width)
  if width < 1 then
    return ''
  end
  if vim.fn.strdisplaywidth(text) <= width then
    return text
  end
  local chars = math.min(vim.fn.strchars(text), width - 1)
  local prefix = vim.fn.strcharpart(text, 0, chars)
  while vim.fn.strdisplaywidth(prefix) >= width do
    chars = chars - 1
    prefix = vim.fn.strcharpart(text, 0, chars)
  end
  return prefix .. '…'
end

function M.update(panel)
  if not panel.win or not api.nvim_win_is_valid(panel.win) or vim.w[panel.win].terminal_winbar ~= api.nvim_win_get_buf(panel.win) then
    return
  end
  if #panel.tabs < 2 then
    vim.wo[panel.win].winbar = ''
    return
  end
  local width = api.nvim_win_get_width(panel.win)
  local labels, widths, first, last = {}, {}, 1, 1
  local total = 3
  local max_label = math.min(18, math.max(1, math.floor((width - 7) / 2) - 5))
  for i, tab in ipairs(panel.tabs) do
    labels[i] = clip(tab.id .. ' ' .. tab.name, math.min(max_label, width - 8))
    widths[i] = vim.fn.strdisplaywidth(labels[i]) + 5
    total = total + widths[i]
    if tab == panel.active then
      first, last = i, i
    end
  end
  local remaining = width - 3 - (total > width and 4 or 0) - (widths[first] or 0)
  while labels[first - 1] or labels[last + 1] do
    local left = widths[first - 1] or math.huge
    local right = widths[last + 1] or math.huge
    if right <= remaining then
      last, remaining = last + 1, remaining - right
    elseif left <= remaining then
      first, remaining = first - 1, remaining - left
    else
      break
    end
  end

  local bar = {}
  local click = "%%%d@v:lua.require'lu5je0.ext.terminal.winbar'._click%s@"
  local function overflow(index, arrow)
    local tab = panel.tabs[index]
    if tab and width >= 12 then
      bar[#bar + 1] = '%#BufferLineFill#' .. click:format(tab.buf, '') .. arrow .. '%T'
    end
  end
  overflow(first - 1, '‹ ')
  for i = first, last do
    local tab = panel.tabs[i]
    if not tab or width < 8 then
      break
    end
    local selected = tab == panel.active and 'Selected' or ''
    bar[#bar + 1] = ('%%#BufferLineBuffer%s#' .. click .. ' %s %%T'):format(selected, tab.buf, '', labels[i]:gsub('%%', '%%%%'))
    bar[#bar + 1] = ('%%#BufferLineClose%s#' .. click .. ' × %%T'):format(selected, tab.buf, '_close')
  end
  overflow(last + 1, ' ›')
  bar[#bar + 1] = '%#BufferLineFill#%=' .. click:format(0, '') .. (width >= 3 and ' + ' or '+') .. '%T'
  vim.wo[panel.win].winbar = table.concat(bar)
end

local function click(id, button, close)
  if button == 'l' then
    require('lu5je0.ext.terminal.panel').click(vim.fn.getmousepos().winid, id, close)
  end
end

function M._click(id, _, button)
  click(id, button, false)
end

function M._click_close(id, _, button)
  click(id, button, true)
end

return M
