local config = require('lu5je0.ext.sidebar.config')
local M = {}

function M.append_graph_spans(highlights, graph, line, col)
  for _, span in ipairs(graph.spans) do
    highlights[#highlights + 1] = {
      line = line,
      col_start = col + span.first,
      col_end = col + span.last,
      hl = span.color == -1 and 'SidebarHistoryGraphCommit' or ('SidebarHistoryGraph' .. span.color),
    }
  end
end

local function apply_graph_color(group, color, bold)
  local fg = color.fg
  if color.ctermfg then
    fg = vim.g['terminal_color_' .. color.ctermfg] or fg
  elseif fg == 'fg' then
    fg = vim.api.nvim_get_hl(0, { name = 'Normal', link = false }).fg
  end
  vim.api.nvim_set_hl(0, group, { fg = fg, ctermfg = color.ctermfg, bold = bold, default = true })
end

function M.apply()
  for _, hl in ipairs(config.highlights) do
    vim.api.nvim_set_hl(0, hl[1], hl[2])
  end
  local graph = config.history_graph
  for i, color in ipairs(graph.lanes) do
    apply_graph_color('SidebarHistoryGraph' .. (i - 1), color, false)
    apply_graph_color('SidebarHistoryGraph' .. (i - 1 + #graph.lanes), color, true)
  end
  apply_graph_color('SidebarHistoryGraphCommit', graph.commit)
end

return M
