local M = {}

local log_path = vim.fn.stdpath('log') .. '/git-status.log'
local batch_counter = 0

-- ── logging ─────────────────────────────────────────────

local function log_write(line)
  vim.fn.writefile({ line }, log_path, 'a')
end

local function log_timestamp()
  return os.date('%Y-%m-%d %H:%M:%S')
end

local function log_new_batch_id()
  batch_counter = batch_counter + 1
  return string.format('%08x', (os.time() * 256 + batch_counter) % 0xffffffff)
end

function M.log_batch(action, kind, count, body_fn)
  local id = log_new_batch_id()
  local files_word = count == 1 and 'file' or 'files'
  log_write(string.format('%s [%s] BEGIN %s %s (%d %s)', log_timestamp(), id, action, kind, count, files_word))
  local ok_count = body_fn(function(msg)
    log_write(string.format('%s [%s]   %s', log_timestamp(), id, msg))
  end)
  local status
  if (ok_count or count) == count then
    status = 'ok'
  elseif (ok_count or count) == 0 then
    status = 'fail'
  else
    status = 'partial'
  end
  log_write(string.format('%s [%s] END %s %s %d/%d', log_timestamp(), id, action, status, ok_count or count, count))
end

local index = require('lu5je0.ext.git.common.index-snapshot')
local worktree = require('lu5je0.ext.git.common.worktree-snapshot')

local function stash_git(root, args)
  local result = vim.system(vim.list_extend({ 'git', 'stash' }, args), { cwd = root, text = true }):wait()
  if result.code ~= 0 then error(vim.trim(result.stderr or 'Stash operation failed'), 0) end
  return result.stdout
end

local function apply(root, op, from, to, prepared)
  if op.type == 'file' then
    worktree.restore(root, op, to, prepared)
  elseif op.type == 'index' then
    index.restore(root, op, from, to)
  elseif op.type == 'unstage' then
    return index.change(root, op.paths, { 'reset', '--' })
  elseif op.type == 'stash' then
    if to == 'before' then
      stash_git(root, { 'store', '-m', op.message, op.sha })
    else
      for ref, sha in stash_git(root, { 'list', '--format=%gd %H' }):gmatch('(%S+) (%x+)') do
        if sha == op.sha then
          stash_git(root, { 'drop', ref })
          return op
        end
      end
      error('Stash not found', 0)
    end
  else
    error('Unknown Git operation: ' .. tostring(op.type), 0)
  end
  return op
end

-- Transfer each successful operation as it completes. If a later step fails,
-- roll back in reverse order. Any rollback failure stays on the history stacks.
function M.transfer(root, source, dest, from, to)
  local entry = source[#source]
  if not entry then return false end
  local moved = { label = entry.label, ops = {} }
  local ok, err = pcall(function()
    local prepared = worktree.prepare(root, entry.ops, from, to)
    while #entry.ops > 0 do
      local op = apply(root, entry.ops[#entry.ops], from, to, prepared)
      table.remove(entry.ops)
      table.insert(moved.ops, op)
    end
  end)
  if not ok then
    while #moved.ops > 0 do
      local op = moved.ops[#moved.ops]
      local restored, rollback_err = pcall(function()
        local prepared = worktree.prepare(root, { op }, to, from)
        apply(root, op, to, from, prepared)
      end)
      if not restored then
        err = tostring(err) .. '\nRollback failed: ' .. tostring(rollback_err)
        break
      end
      table.remove(moved.ops)
      table.insert(entry.ops, op)
    end
    vim.notify(tostring(err), vim.log.levels.ERROR)
  end
  if #entry.ops == 0 then table.remove(source) end
  if #moved.ops > 0 then table.insert(dest, moved) end
  return ok
end

return M
