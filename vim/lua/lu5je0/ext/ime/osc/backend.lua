-- OSC 1337 SetUserVar carries one ASCII digit, encoded once as Base64.
local M = {}
local osc = {
  normal = '\27]1337;SetUserVar=ime_enabled=MA==\7',
  insert = '\27]1337;SetUserVar=ime_enabled=MQ==\7',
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

-- Releasing the pane's IME leaves the system input source unchanged.
local term = vim.env.TERM
local ssh = vim.env.SSH_TTY or vim.env.SSH_CLIENT or vim.env.SSH_CONNECTION
local use_exit_helper = not ssh and (term == 'xterm-pico' or term == 'xterm-kitty')

function M.on_exit()
  M.insert()
  if use_exit_helper then
    require('lu5je0.ext.tui-bridge.ext.im').ascii_now()
  end
end

function M.setup()
  if use_exit_helper then
    require('lu5je0.ext.tui-bridge.tui-bridge').prepare_exit()
  end
  return M
end

return M
