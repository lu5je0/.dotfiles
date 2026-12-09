local M = {}

function M.skip(reason, partial)
  print('SKIP: ' .. reason)
  if not partial then
    os.exit(vim.env.NVIM_TEST_SUITE == '1' and 77 or 0)
  end
end

return M
