local panel = require('lu5je0.ext.terminal.panel')
local session = require('lu5je0.ext.terminal.session')
local M = {}

local leave_terminal = [[<C-\><C-n>]]
local function panel_cmd(action)
  return "<Cmd>lua require('lu5je0.ext.terminal.panel')." .. action .. '<CR>'
end

function M.setup_buffer(buf)
  local opts = { buffer = buf, silent = true }
  vim.keymap.set('n', '<C-a>', '<Nop>', opts)
  vim.keymap.set('n', '<C-x>', '<Nop>', opts)
  local tab = session.get(buf)
  if panel.is_shell_tab(tab) then
    vim.keymap.set('n', '<C-w>c', panel.add_tab, opts)
    vim.keymap.set('t', '<C-w>c', leave_terminal .. panel_cmd('add_tab()'), opts)
    for key, step in pairs { n = 1, p = -1 } do
      vim.keymap.set('n', '<C-w>' .. key, function()
        panel.cycle_tab(step)
      end, opts)
      vim.keymap.set('t', '<C-w>' .. key, leave_terminal .. panel_cmd(('cycle_tab(%d)'):format(step)), opts)
    end
    for id = 1, 9 do
      vim.keymap.set({ 'n', 't' }, '<C-w>' .. id, function()
        panel.select_tab(id)
      end, opts)
    end
  elseif not tab and vim.api.nvim_get_current_buf() == buf then
    vim.cmd.startinsert()
  end
end

function M._normal_mode()
  local tab = session.get(vim.api.nvim_get_current_buf())
  if tab then
    tab.normal = true
  end
end

function M.setup(run_selection)
  local opts = { silent = true }
  local toggle = panel_cmd('toggle()')
  local function toggle_count()
    panel.toggle { id = vim.v.count > 0 and vim.v.count or nil }
  end
  for _, lhs in ipairs { '<M-i>', '<D-i>', '<C-}>' } do
    vim.keymap.set('n', lhs, lhs == '<C-}>' and toggle_count or panel.toggle, opts)
    vim.keymap.set('i', lhs, '<Esc>' .. toggle, opts)
    vim.keymap.set('t', lhs, leave_terminal .. toggle, opts)
  end
  vim.keymap.set('x', '<M-i>', run_selection, { silent = true, desc = 'run selection in terminal' })
  for key, direction in pairs { L = 'vertical', J = 'horizontal', F = 'float' } do
    vim.keymap.set('t', '<C-w>' .. key, leave_terminal .. panel_cmd(('change_direction(%q)'):format(direction)), opts)
  end
  for _, key in ipairs { 'h', 'j', 'k', 'l' } do
    vim.keymap.set('t', '<C-' .. key .. '>', leave_terminal .. '<C-w>' .. key, opts)
  end
  vim.keymap.set('t', '<C-q>', leave_terminal .. [[<Cmd>lua require('lu5je0.ext.terminal.keymaps')._normal_mode()<CR>]], opts)
  vim.keymap.set('n', '<leader>go', panel.toggle_lazygit, opts)
end

return M
