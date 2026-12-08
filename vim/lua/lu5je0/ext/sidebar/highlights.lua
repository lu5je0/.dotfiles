local config = require('lu5je0.ext.sidebar.config')
local M = {}

function M.apply()
  for _, hl in ipairs(config.highlights) do
    vim.api.nvim_set_hl(0, hl[1], hl[2])
  end
  -- Tig's palette-0..13: seven ANSI colors, followed by their bold forms.
  local palette = { 5, 3, 6, 2, -1, 7, 1 }
  local fallback = { [1] = '#cd0000', [2] = '#00cd00', [3] = '#cdcd00', [4] = '#0000ee', [5] = '#cd00cd', [6] = '#00cdcd', [7] = '#e5e5e5' }
  local normal = vim.api.nvim_get_hl(0, { name = 'Normal', link = false }).fg
  for i = 0, 13 do
    local color = palette[i % 7 + 1]
    vim.api.nvim_set_hl(0, 'SidebarHistoryGraph' .. i, {
      fg = color == -1 and normal or (vim.g['terminal_color_' .. color] or fallback[color]),
      ctermfg = color ~= -1 and color or nil, bold = i >= 7, default = true,
    })
  end
  vim.api.nvim_set_hl(0, 'SidebarHistoryGraphCommit', {
    fg = vim.g.terminal_color_4 or fallback[4], ctermfg = 4, default = true,
  })
end

return M
