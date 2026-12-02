local M = {}

M.options = {
  max_name_length = 13,
  tab_size = 18,
  show_devicons = true,
  modified_icon = '●',
  close_icon = '󰅖',
  truncate_marker = '…',
  show_close_icon = 'selected',
}

M.winbar_overrides = {
  { match = { buftype = 'terminal' }, show = false },
  { match = { filetype = 'diff', buftype = 'nofile' }, show = false },
  { match = { filetype = 'undotree' }, text = '%=Undotree%=' },
}

function M.setup_keymaps()
  local actions = require('lu5je0.ext.winbar.actions')
  local pick = require('lu5je0.ext.winbar.pick')
  local drag = require('lu5je0.ext.winbar.drag')

  vim.keymap.set('n', '<leader>0', function() pick.start() end, { silent = true })

  vim.keymap.set({ 'n', 'i', 'v' }, '<LeftDrag>', drag.left_drag, { expr = true, silent = true })
  vim.keymap.set({ 'n', 'i', 'v' }, '<LeftRelease>', drag.left_release, { expr = true, silent = true })

  for i = 1, 9 do
    vim.keymap.set('n', '<leader>' .. i, function()
      actions.go_to_ordinal(i)
    end, { silent = true })
  end

  for i = 1, 9 do
    vim.keymap.set('n', '<space>' .. i, i .. "gt", { silent = true })
  end

  vim.keymap.set('n', '<leader>to', function() actions.close_others() end, { silent = true })
  vim.keymap.set('n', '<leader>th', function() actions.close_left() end, { silent = true })
  vim.keymap.set('n', '<leader>tl', function() actions.close_right() end, { silent = true })
  vim.keymap.set('n', '<left>', function() actions.cycle(-1) end, { silent = true })
  vim.keymap.set('n', '<right>', function() actions.cycle(1) end, { silent = true })
end

return M
