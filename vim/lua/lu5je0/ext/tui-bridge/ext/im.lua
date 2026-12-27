local M = {}

local state = {
  bridge = nil
}

function M.setup()
  state.bridge = require('lu5je0.ext.tui-bridge.tui-bridge').singleton()
  return M
end

function M.normal()
  state.bridge.call('ime', 'normal', {}, { wait_response = false })
end

function M.insert()
  state.bridge.call('ime', 'insert', {}, { wait_response = false })
end

--- Switch the input source to ASCII, for use on exit.
function M.ascii_now()
  return require('lu5je0.ext.tui-bridge.tui-bridge').call_detached('ime', 'normal')
end

return M
