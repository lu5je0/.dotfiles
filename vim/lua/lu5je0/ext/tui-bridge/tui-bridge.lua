local M = {}
local uv = vim.uv
local installer = require('lu5je0.ext.tui-bridge.installer').default()

local socket_path
if
  (vim.fn.has('linux') == 1 or vim.fn.has('mac') == 1)
  and vim.fn.has('wsl') == 0
  and not (vim.env.WSL_DISTRO_NAME or vim.env.SSH_TTY or vim.env.SSH_CLIENT or vim.env.SSH_CONNECTION)
then
  local runtime = vim.env.XDG_RUNTIME_DIR
  if vim.fn.has('linux') == 1 and runtime and runtime:sub(1, 1) == '/' then
    socket_path = runtime .. '/tui-bridge/socket'
  elseif vim.env.HOME then
    socket_path = vim.env.HOME .. '/.local/state/tui-bridge/socket'
  end
end

local current, opening
local ready = {}
local next_id = 0

local function close(handle)
  if handle and not handle:is_closing() then
    handle:close()
  end
end

local connect

local function disconnect(conn, reason)
  if current ~= conn then
    return
  end
  current = nil
  close(conn.input)
  close(conn.output)
  for _, finish in pairs(conn.pending) do
    finish(nil, reason)
  end
  -- Reconnect after a daemon restart. A peer that immediately closes must
  -- never cause a tight loop. Requests already sent are never replayed.
  if conn.shared and conn.received then
    vim.schedule(connect)
  end
end

local function process_line(conn, line)
  local ok, resp = pcall(vim.json.decode, line)
  if not ok or type(resp) ~= 'table' or type(resp.id) ~= 'number' then
    return
  end
  conn.received = true
  local finish = conn.pending[resp.id]
  if not finish then
    return
  end
  if resp.ok == true then
    finish(resp.result)
  else
    local err = type(resp.error) == 'table' and resp.error or {}
    finish(nil, ('%s: %s'):format(err.code or 'unknown_error', err.message or ''))
  end
end

local function attach(input, output)
  local conn = { input = input, output = output, shared = input == output, pending = {} }
  current, opening = conn, false
  local buffer = ''
  local started, err = output:read_start(function(read_err, data)
    if not data then
      disconnect(conn, read_err or 'disconnected')
      return
    end
    buffer = buffer .. data
    local first = 1
    while true do
      local idx = buffer:find('\n', first, true)
      if not idx then
        buffer = buffer:sub(first)
        break
      end
      process_line(conn, buffer:sub(first, idx - 1))
      first = idx + 1
    end
  end)
  if not started then
    disconnect(conn, err)
    return
  end
  for _, callback in ipairs(ready) do
    vim.schedule(callback)
  end
  ready = {}
end

local function start_helper()
  if vim.v.exiting ~= vim.NIL then
    return
  end
  installer.on_ready(function(path)
    local input, output = uv.new_pipe(false), uv.new_pipe(false)
    local handle
    if input and output then
      handle = uv.spawn(path, { args = { '-i' }, stdio = { input, output, nil } }, function()
        close(handle)
      end)
    end
    if not handle then
      opening = false
      close(input)
      close(output)
      vim.notify('启动 TUI Bridge 进程失败', vim.log.levels.ERROR, { title = 'TUI Bridge' })
      return
    end
    attach(input, output)
  end)
end

-- A cold connection asks the executable to activate launchd or start a
-- detached server. Retry once, never start one private daemon per editor.
local function activate(retried)
  if not socket_path then
    start_helper()
    return
  end
  if retried then
    opening = false
    return
  end
  installer.ensure(function(path)
    if not path or vim.v.exiting ~= vim.NIL then
      opening = false
      return
    end
    vim.system({ path, '--ensure' }, { timeout = 1500 }, vim.schedule_wrap(function(result)
      opening = false
      if result.code == 0 then
        connect(true)
      else
        vim.notify('无法启动共享 tui-bridge，请检查用户服务或更新二进制', vim.log.levels.WARN)
      end
    end))
  end)
end

connect = function(retried)
  if current or opening or vim.v.exiting ~= vim.NIL then
    return
  end
  opening = true
  local stat = socket_path and uv.fs_lstat(socket_path)
  local pipe = stat and stat.type == 'socket' and stat.uid == uv.getuid() and uv.new_pipe(false)
  if not pipe then
    activate(retried)
    return
  end

  local timer = vim.defer_fn(function()
    close(pipe)
    activate(retried)
  end, 500)
  local function connected(err)
    if pipe:is_closing() then
      return
    end
    close(timer)
    if err then
      close(pipe)
      vim.schedule(function() activate(retried) end)
      return
    end
    attach(pipe, pipe)
  end
  if not pipe:connect2(socket_path, { no_truncate = true }, connected) then
    connected('connect_failed')
  end
end

function M.on_ready(callback)
  if current then
    vim.schedule(callback)
    return
  end
  table.insert(ready, callback)
  connect()
end

-- Prepare the shared connection before VimLeavePre, which cannot wait.
function M.prepare_exit()
  if socket_path then
    connect()
  else
    installer.ensure()
  end
end

function M.singleton()
  return M
end

local function encode(module, method, params, id)
  if params == nil or (type(params) == 'table' and next(params) == nil) then
    params = vim.empty_dict()
  end
  return vim.json.encode { id = id, module = module, method = method, params = params }
end

function M.call(module, method, params, opts)
  opts = opts or {}
  local callback = opts.callback
  local conn = current
  if not conn then
    connect()
    if callback then
      vim.schedule(function()
        callback(nil, 'process_not_running')
      end)
    end
    return nil, 'process_not_running'
  end

  next_id = next_id + 1
  local id = next_id
  local payload = encode(module, method, params, id) .. '\n'
  local timeout = opts.timeout or 1500
  local result, failure, timer
  if callback or opts.wait_response then
    conn.pending[id] = function(value, err)
      conn.pending[id] = nil
      result, failure = value, err
      if callback then
        close(timer)
        vim.schedule(function()
          callback(value, err)
        end)
      end
    end
    if callback then
      timer = vim.defer_fn(function()
        if conn.pending[id] then
          conn.pending[id](nil, 'timeout')
        end
      end, timeout)
    end
  end

  local written, err = conn.input:write(payload, function(write_err)
    if write_err then
      disconnect(conn, write_err)
    end
  end)
  if not written then
    disconnect(conn, err)
    return nil, err
  end
  if callback or not opts.wait_response then
    return true
  end

  vim.wait(timeout, function()
    return conn.pending[id] == nil
  end, 1)
  if conn.pending[id] then
    conn.pending[id] = nil
    return nil, 'timeout'
  end
  return result, failure
end

function M.call_detached(module, method, params)
  -- The daemon survives editor exit. Only a complete nonblocking write is
  -- safe here: Neovim can quit before libuv flushes any queued bytes.
  if current and current.shared then
    next_id = next_id + 1
    local line = encode(module, method, params, next_id) .. '\n'
    local written = current.input:try_write(line)
    if written == #line then
      return true
    end
    if written and written > 0 then
      disconnect(current, 'partial_write')
    end
  end
  local path = installer.installed_path()
  if not path then
    return false
  end
  return vim.fn.jobstart({ path, '-j', encode(module, method, params, 1) }, {
    detach = true,
    stdin = 'null',
    stdout = 'null',
    stderr = 'null',
  }) > 0
end

return M
