-- OSC 1337 SetUserVar carries Base64-encoded ASCII values.
local M = {}
local osc = {
  normal = '\27]1337;SetUserVar=ime_enabled=MA==\7',
  insert = '\27]1337;SetUserVar=ime_enabled=MQ==\7',
  english = '\27]1337;SetUserVar=ime_mode=ZW4=\7',
}

-- tmux requires allow-passthrough and doubled ESC bytes inside DCS.
if vim.env.TMUX and vim.env.TMUX ~= '' then
  for mode, seq in pairs(osc) do
    osc[mode] = '\27Ptmux;' .. seq:gsub('\27', '\27\27') .. '\27\\'
  end
end

local debug_log = vim.env.IME_DEBUG_LOG
local function send(method)
  if debug_log then
    local f = io.open(debug_log, 'a')
    if f then
      f:write(('%.3f %s mode=%s\n'):format(vim.uv.hrtime() / 1e9, method, vim.api.nvim_get_mode().mode))
      f:close()
    end
  end
  -- Queue with the TUI renderer so a partial redraw cannot split the OSC.
  vim.api.nvim_ui_send(osc[method])
end

function M.insert()
  send('insert')
end

function M.normal()
  send('normal')
end

M.ascii_mode = M.normal

-- Release the pane first. Language requests are ignored while IME is paused.
function M.on_exit()
  M.insert()
  send('english')
end

function M.setup()
  return M
end

return M
