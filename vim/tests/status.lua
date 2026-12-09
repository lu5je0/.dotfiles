local M = {}

function M.skip(reason, partial)
  print('SKIP: ' .. reason)
  local marker = vim.env.NVIM_TEST_SKIP_FILE
  if marker then
    assert(vim.fn.writefile({ reason }, marker, 'a') == 0, '无法记录跳过原因')
  end
  if not partial then
    os.exit(marker and 77 or 0)
  end
end

return M
