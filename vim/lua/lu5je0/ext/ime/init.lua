local M = {}

local env_keeper = require('lu5je0.ext.env-keeper')

local state = {
  backend = nil,
  applied = nil,
  typing_contexts = {},
  exiting = false,
}

local rate_limiter
local profile_timer = nil

-- ── config helpers ────────────────────────────────────────────

local function save_last_ime_enabled()
  return env_keeper.get('save_last_ime', true)
end

local function toggle_save_last_ime()
  local next_v = not save_last_ime_enabled()
  env_keeper.set('save_last_ime', next_v)
  print(next_v and 'keep last ime enabled' or 'keep last ime disabled')
end

local function select_backend_module()
  local term, program = vim.env.TERM, vim.env.TERM_PROGRAM
  if program == 'WezTerm' or term == 'xterm-kitty' or term == 'xterm-pico'
    or vim.env.WEZTERM_PANE or vim.env.TMUX then
    return 'lu5je0.ext.ime.osc.backend'
  end
  if vim.fn.has('wsl') == 1 then
    return 'lu5je0.ext.ime.tui-bridge.backend'
  end
  if vim.fn.has('mac') == 1 then
    return 'lu5je0.ext.ime.mac.backend'
  end
  if vim.fn.has('linux') == 1 and not vim.env.SSH_TTY then
    return 'lu5je0.ext.ime.tui-bridge.backend'
  end
  return 'lu5je0.ext.ime.osc.backend'
end

-- ── public API ────────────────────────────────────────────────

--- Which IME state a Neovim mode wants. Insert / replace / select / cmdline /
--- terminal are all "typing" modes; everything else is a command mode.
local function wanted_for_mode(mode)
  local m = mode:sub(1, 1)
  if m == 'i' or m == 'R' or m == 's' or m == 'c' or m == 't' then
    return 'insert'
  end
  return 'normal'
end

--- Mode transitions are never throttled: dropping the final transition can leave
--- the terminal IME disabled. Same-mode triggers only re-assert external state;
--- normal re-assertions must not overwrite the input source saved on transition.
local function apply(want)
  if not state.backend or state.exiting then return end
  if want == 'insert' and not save_last_ime_enabled() then return end

  local changed = state.applied ~= want
  if not changed and not rate_limiter:get() then return end

  if profile_timer then profile_timer.begin_timer() end
  if not changed and want == 'normal' then
    state.backend.ascii_mode()
  else
    state.backend[want]()
  end
  state.applied = want
  if profile_timer then profile_timer.end_timer() end
end

local function wanted_for_context()
  if next(state.typing_contexts) then return 'insert' end
  return wanted_for_mode(vim.api.nvim_get_mode().mode)
end

local function sync()
  apply(wanted_for_context())
end

-- Exit bypasses throttling, then prevents late mode/focus/ready callbacks from
-- changing the mode after handing the terminal back to the shell.
local function exit_now(suspend)
  if not state.backend then return end
  if suspend then
    (state.backend.on_suspend or state.backend.on_exit)()
  else
    state.exiting = true
    state.backend.on_exit()
  end
end

function M.normal()
  apply('normal')
end

function M.resync()
  state.applied = nil
  sync()
end

function M.set_typing_context(name, active)
  state.typing_contexts[name] = active and true or nil
  sync()
end

-- ── autocmds ──────────────────────────────────────────────────

local function wire_status_autocmds()
  local group = vim.api.nvim_create_augroup('ime-status', { clear = true })

  -- One authoritative event: ModeChanged cannot miss a pairing the way
  -- InsertEnter/InsertLeave, CmdlineEnter/Leave and TermEnter/Leave can, and it
  -- also covers modes those six never reported.
  vim.api.nvim_create_autocmd('ModeChanged', {
    group = group,
    pattern = '*:*',
    callback = function() sync() end,
  })

  -- Self-healing: re-assert whenever we (re)gain control of the window, since a
  -- shell in :terminal may have moved the state while we were not looking.
  vim.api.nvim_create_autocmd({ 'FocusGained', 'BufEnter', 'WinEnter' }, {
    group = group,
    callback = function() sync() end,
  })

  -- Quitting or suspending hands the terminal back to the shell, so never leave
  -- it in a state the user cannot type in.
  vim.api.nvim_create_autocmd('VimLeavePre', {
    group = group,
    callback = function() exit_now() end,
  })

  vim.api.nvim_create_autocmd('VimSuspend', {
    group = group,
    callback = function() exit_now(true) end,
  })

  vim.api.nvim_create_autocmd('VimResume', {
    group = group,
    callback = function() sync() end,
  })
end

-- ── entry ─────────────────────────────────────────────────────

function M.setup()
  if #vim.api.nvim_list_uis() == 0 then return end

  state.backend = require(select_backend_module()).setup()
  rate_limiter = require('lu5je0.lang.ratelimiter'):create(20, 0.5)

  vim.keymap.set('n', '<leader>vi', toggle_save_last_ime)
  vim.api.nvim_create_user_command('ImProfile', function(opts)
    local arg = opts.args
    local enable
    if arg == 'on' then
      enable = true
    elseif arg == 'off' then
      enable = false
    else
      enable = profile_timer == nil
    end
    profile_timer = enable and require('lu5je0.lang.timer') or nil
    print('ImProfile: ' .. (enable and 'on' or 'off'))
  end, { nargs = '?', complete = function() return { 'on', 'off' } end })

  wire_status_autocmds()
  -- deferred so a backend that writes escapes does not race the TUI startup
  vim.schedule(sync)
end

return M
