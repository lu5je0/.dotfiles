local api = vim.api
local panel = require('lu5je0.ext.terminal.panel')
local session = require('lu5je0.ext.terminal.session')

local M = {
  toggle = panel.toggle,
  change_terminal_direction = panel.change_direction,
  send_to_terminal = panel.send,
}

function M.run_select_in_terminal()
  M.send_to_terminal(require('lu5je0.core.visual').get_visual_selection_as_string())
end

function M.setup()
  local keymaps = require('lu5je0.ext.terminal.keymaps')
  require('lu5je0.ext.terminal.commands').setup()

  local group = api.nvim_create_augroup('DotfilesTerminal', { clear = true })
  api.nvim_create_autocmd('TermOpen', {
    group = group,
    callback = function(ev)
      keymaps.setup_buffer(ev.buf)
    end,
  })
  -- When TermOpen triggers setup, its buffer needs the mappings immediately.
  if vim.bo.buftype == 'terminal' then
    keymaps.setup_buffer(api.nvim_get_current_buf())
  end
  api.nvim_create_autocmd('TermEnter', {
    group = group,
    callback = function(ev)
      local tab = session.get(ev.buf)
      if tab then
        tab.normal = false
      end
    end,
  })
  api.nvim_create_autocmd({ 'BufEnter', 'WinEnter' }, {
    group = group,
    callback = function(ev)
      panel.resume_input(ev.buf)
    end,
  })
  api.nvim_create_autocmd('VimResized', { group = group, callback = panel.resize_floats })
  api.nvim_create_autocmd('WinResized', { group = group, callback = panel.refresh_winbar })
  keymaps.setup(M.run_select_in_terminal)
end

return M
