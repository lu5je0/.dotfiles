-- nvim_input queues typed keys. Cursor actions and session mappings run on
-- successive turns of the child's event loop, after the typed command.
local M = {}

function M.settle(chan)
  vim.rpcrequest(chan, 'nvim_exec_lua', [[
    _G.input_settled = false
    vim.schedule(function()
      vim.schedule(function() _G.input_settled = true end)
    end)
  ]], {})
  assert(vim.wait(2000, function()
    return vim.rpcrequest(chan, 'nvim_exec_lua', 'return _G.input_settled', {})
  end, 1), 'timed out waiting for multicursor input')
end

function M.feed(chan, keys)
  vim.rpcrequest(chan, 'nvim_input', keys)
  M.settle(chan)
end

return M
