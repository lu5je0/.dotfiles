local M = {}
local guard = require('lu5je0.ext.multicursor.guard')
local actions = require('lu5je0.ext.diff-base.actions')

function M.reset_hunk()
  guard.preserve(function(done, lines)
    actions.reset_hunk(lines)
    done()
  end)
end

function M.reset_buffer()
  guard.preserve(function(done)
    actions.reset_buffer()
    done()
  end)
end

return M
