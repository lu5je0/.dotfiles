local lifecycle = require('lu5je0.ext.sidebar.lifecycle')
local parser = require('lu5je0.ext.sidebar.sources.git_changes.parser')
local git_status = require('lu5je0.ext.sidebar.git_status')

local M = {}

local function reveal_change(ts, filepath, render)
  if not filepath or filepath == '' then return false end
  local root = parser.git_root()
  if not root then return false end
  local relative = vim.fs.relpath(root, filepath)
  if not relative then return false end
  for _, file in ipairs(ts.sections.changes) do
    if file.path == relative then
      local folded = not ts._expanded.changes
      ts._expanded.changes = true
      local dirs = ts._dir_states.changes
      for dir in vim.fs.parents(filepath) do
        if dir == root then break end
        if dirs[dir] == false then
          dirs[dir] = true
          folded = true
        end
      end
      if folded then render() end
      return true
    end
  end
  return false
end

function M.locate(ctx, filepath, render)
  local ts = ctx.state.git_changes
  local first = not ts._first_located
  ts._first_located = true

  local function locate()
    local matched = reveal_change(ts, filepath, render)
    if not matched and not first then return end
    for line, item in ipairs(ts.display_items) do
      if item.type == 'file' and (not matched or item.node.abs_path == filepath) then
        vim.api.nvim_win_set_cursor(ctx.state.win, { line, 0 })
        vim.api.nvim_win_call(ctx.state.win, function() vim.cmd('normal! zz') end)
        return
      end
    end
  end

  -- enter has rendered the cache. Recheck after the shared refresh if it was stale.
  if ts.sections.changes then locate() end
  local status = ctx.state.git_status
  if status.timer or status.running then
    git_status.refresh_for(ctx.tabpage, function(_, changed)
      if changed and lifecycle.is_current(ctx) then locate() end
    end)
  end
end

return M
