local M = {}

M.parsers = {
  'json', 'python', 'java', 'bash', 'go', 'vim', 'lua', 'cpp', 'c',
  'rust', 'toml', 'yaml', 'markdown', 'http', 'typescript',
  'javascript', 'sql', 'html', 'json5', 'regex', 'vue',
  'css', 'dockerfile', 'vimdoc', 'query', 'xml', 'groovy',
  'arthas', 'plantuml', 'nix'
}

-- jsonc reuses the json parser and is not an installable parser name.
M.filetypes = vim.list_extend(vim.deepcopy(M.parsers), { 'jsonc' })

-- Diff previews share editor highlighting but keep their native diff folds.
function M.start_highlighting(bufnr)
  local ft = vim.bo[bufnr].filetype
  if not vim.tbl_contains(M.filetypes, ft) or not pcall(vim.treesitter.start, bufnr) then
    return false
  end
  vim.bo[bufnr].syntax = ft
  vim.api.nvim_set_hl(0, '@constructor.lua', { fg = '#ABB2BF' })
  return true
end

M.setup_custom_parsers = function()
  ---@diagnostic disable: missing-fields
  vim.api.nvim_create_autocmd('User', { pattern = 'TSUpdate', callback = function()
    require('nvim-treesitter.parsers').arthas = {
      install_info = {
        path = vim.fn.stdpath('config') .. '/parsers/tree-sitter-arthas',
      },
      filetype = 'arthas',
    }
    require('nvim-treesitter.parsers').plantuml = {
      install_info = {
        path = vim.fn.stdpath('config') .. '/parsers/tree-sitter-plantuml',
      },
      filetype = 'plantuml',
    }
  end })
end

M.setup = function()
  M.setup_custom_parsers()

  require("nvim-treesitter").install(M.parsers)
  require('lu5je0.ext.fold').setup()

  local function attach(bufnr)
    if not vim.api.nvim_buf_is_valid(bufnr) then
      return
    end

    if vim.bo[bufnr].buftype ~= '' then
      return
    end

    if not M.start_highlighting(bufnr) then
      return
    end

    vim.api.nvim_buf_call(bufnr, function()
      vim.cmd('doautocmd <nomodeline> User TreesitterAttach')
    end)
  end

  vim.api.nvim_create_autocmd('FileType', {
    pattern = M.filetypes,
    callback = function(args)
      attach(args.buf)
    end,
  })

  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    attach(bufnr)
  end
end

return M
