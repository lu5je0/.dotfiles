-- Run: nvim --headless -u NONE -i NONE -n -l vim/tests/ext/tui-bridge/socket_spec.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h:h')
vim.opt.rtp:prepend(root)
local uv = vim.uv
local tmp = assert(uv.fs_mkdtemp('/tmp/nvim-tui-bridge-XXXXXX'))
vim.env.XDG_RUNTIME_DIR = tmp
vim.env.WSL_DISTRO_NAME, vim.env.SSH_TTY, vim.env.SSH_CLIENT, vim.env.SSH_CONNECTION = nil, nil, nil, nil
local has = vim.fn.has
local mac = false
vim.fn.has = function(feature)
  if feature == 'mac' then return mac and 1 or 0 end
  if feature == 'linux' then
    return mac and 0 or 1
  end
  if feature == 'wsl' then
    return 0
  end
  return has(feature)
end

local helper, starts = tmp .. '/helper', 0
vim.fn.writefile({ '#!/bin/sh', 'test "$1" = -i || exit 1', 'while read -r line; do printf "%s\\n" \'{"id":1,"ok":true,"result":{"text":"helper"}}\'; done' }, helper)
vim.fn.setfperm(helper, 'rwx------')
local installer = {}
function installer.on_ready(callback)
  starts = starts + 1
  vim.schedule(function()
    callback(helper)
  end)
end
package.loaded['lu5je0.ext.tui-bridge.installer'] = {
  default = function()
    return installer
  end,
}
local module = 'lu5je0.ext.tui-bridge.tui-bridge'
local socket = tmp .. '/tui-bridge/socket'
assert(uv.fs_mkdir(tmp .. '/tui-bridge', 448))
local listener = assert(uv.new_pipe(false))
assert(listener:bind(socket))

local peers, requests = {}, {}
assert(listener:listen(4, function()
  local peer = assert(uv.new_pipe(false))
  assert(listener:accept(peer))
  table.insert(peers, peer)
  local buffer = ''
  peer:read_start(function(_, data)
    if not data then
      peer:close()
      return
    end
    buffer = buffer .. data
    while buffer:find('\n', 1, true) do
      local line
      line, buffer = buffer:match('^([^\n]*)\n(.*)$')
      local req = vim.json.decode(line)
      table.insert(requests, req)
      if req.method == 'disconnect' then
        peer:close()
        return
      end
      if req.method ~= 'silent' and req.module == 'clipboard' then
        peer:write('{"event":"ime_changed","state":"ascii"}\n{"id":' .. req.id .. ',')
        peer:write('"ok":true,"result":{"text":"socket"}}\n')
      end
    end
  end)
end))

local function wait_for(check)
  assert(vim.wait(1000, check, 2), 'timed out waiting for the test bridge')
end
local bridge = require(module)
local ready = 0
bridge.prepare_exit()
for _ = 1, 2 do
  bridge.on_ready(function()
    ready = ready + 1
  end)
end
assert(ready == 0)
wait_for(function()
  return ready == 2 and #peers == 1
end)
assert(starts == 0)
local async
assert(bridge.call('clipboard', 'output', {}, {
  callback = function(result)
    async = result.text
  end,
}))
local sync = assert(bridge.call('clipboard', 'output', { selection = 'primary' }, { wait_response = true }))
wait_for(function()
  return async
end)
assert(sync.text == 'socket' and async == 'socket')
assert(requests[1].id ~= requests[2].id and requests[2].params.selection == 'primary')
assert(vim.json.encode(requests[1].params) == '{}')
assert(bridge.call_detached('ime', 'normal'))
wait_for(function()
  return #requests == 3
end)
assert(requests[3].method == 'normal' and #peers == 1)
print('PASS shared socket readiness, multiplexed replies, events, and exit request')

local timeout
bridge.call('clipboard', 'silent', {}, {
  timeout = 20,
  callback = function(_, err)
    timeout = err
  end,
})
wait_for(function()
  return timeout == 'timeout'
end)
local lost
bridge.call('clipboard', 'silent', {}, {
  callback = function(_, err)
    lost = err
  end,
})
local _, err = bridge.call('clipboard', 'disconnect', {}, { wait_response = true })
assert(err == 'disconnected', err)
wait_for(function()
  return lost == 'disconnected' and #peers == 2
end)
assert(bridge.call('clipboard', 'output', {}, { wait_response = true }).text == 'socket')
assert(#requests == 7 and starts == 0)
print('PASS timeout, EOF, and reconnect without replaying requests')

-- The editor must be able to quit immediately without waiting for the peer.
local driver = tmp .. '/driver.lua'
vim.fn.writefile(
  vim.split(
    string.format(
      [[
vim.opt.rtp:prepend(%q)
local has = vim.fn.has
vim.fn.has = function(name)
  if name == 'linux' then return 1 end
  if name == 'wsl' then return 0 end
  return has(name)
end
package.loaded['lu5je0.ext.tui-bridge.installer'] = { default = function() return {} end }
local bridge = require(%q)
local ready
bridge.on_ready(function() ready = true end)
assert(vim.wait(1000, function() return ready end))
vim.api.nvim_create_autocmd('VimLeavePre', { callback = function()
  assert(bridge.call_detached('ime', 'normal'))
end })
vim.cmd('qa!')
]],
      root,
      module
    ),
    '\n'
  ),
  driver
)
local child = vim
  .system({ vim.v.progpath, '--headless', '-u', 'NONE', '-i', 'NONE', '-n', '-l', driver }, {
    env = { XDG_STATE_HOME = tmp .. '/state', XDG_CACHE_HOME = tmp .. '/cache' },
  })
  :wait(3000)
assert(child.code == 0, child.stderr)
wait_for(function()
  return #requests == 8
end)
assert(requests[8].module == 'ime' and requests[8].method == 'normal')
print('PASS VimLeavePre delivers a complete exit request without waiting for a reply')

-- A Mac ignores the shell's XDG path and connects to the same per-user
-- socket as launchd. Two editors keep separate connections.
mac = true
vim.env.HOME = tmp
vim.fn.mkdir(tmp .. '/.local/state', 'p')
assert(uv.fs_symlink(tmp .. '/tui-bridge', tmp .. '/.local/state/tui-bridge'))
vim.env.XDG_RUNTIME_DIR = tmp .. '/other'
for _ = 1, 2 do
  package.loaded[module] = nil
  local client = require(module)
  local connected
  client.prepare_exit()
  client.on_ready(function() connected = true end)
  wait_for(function() return connected end)
  assert(client.call('clipboard', 'output', {}, { wait_response = true }).text == 'socket')
end
assert(#peers == 5 and starts == 0)
mac = false
vim.env.XDG_RUNTIME_DIR = tmp
print('PASS two macOS clients share one listener without private helpers')

local function fallback()
  package.loaded[module] = nil
  local client = require(module)
  local done
  client.on_ready(function()
    done = true
  end)
  wait_for(function()
    return done
  end)
  assert(client.call('clipboard', 'output', {}, { wait_response = true }).text == 'helper')
end
vim.env.WSL_DISTRO_NAME = 'test'
fallback()
vim.env.WSL_DISTRO_NAME, vim.env.SSH_TTY = nil, '/dev/pts/1'
fallback()
vim.env.SSH_TTY = nil
assert(#peers == 5 and starts == 2)
print('PASS WSL and SSH keep the interactive helper fallback')

local activations = 0
function installer.ensure(callback)
  activations = activations + 1
  local dir = vim.env.XDG_RUNTIME_DIR .. '/tui-bridge'
  assert(uv.fs_rename(dir, dir .. '.old'))
  assert(uv.fs_symlink(tmp .. '/tui-bridge', dir))
  callback(vim.fn.exepath('true'))
end
for _, stale in ipairs { false, true } do
  local dir = tmp .. '/cold' .. tostring(stale)
  vim.env.XDG_RUNTIME_DIR = dir
  vim.fn.mkdir(dir .. '/tui-bridge', 'p')
  local refused = uv.new_pipe(false)
  if stale then assert(refused:bind(dir .. '/tui-bridge/socket')) end
  local expected = #peers + 1
  package.loaded[module] = nil
  local client = require(module)
  local done
  client.on_ready(function() done = true end)
  wait_for(function() return done and #peers == expected end)
  refused:close()
end
assert(activations == 2 and starts == 2)
listener:close()
print('PASS missing and refused sockets request activation once without a private helper')
vim.fn.delete(tmp, 'rf')
