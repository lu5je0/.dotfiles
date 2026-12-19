-- Plan every destination before writing. The exclusive publish step also
-- protects entries created by another process after the plan was checked.
local publish = require('lu5je0.ext.sidebar.sources.files.fs-edit.publish')
local inside = require('lu5je0.ext.sidebar.sources.files.fs-edit.path_util').inside
local buffers = require('lu5je0.core.buffers')
local uv = vim.uv

local M = {}

function M.clipboard(action, paths)
  local identities = {}
  for _, path in ipairs(paths) do
    local stat, err = uv.fs_lstat(path)
    if not stat then
      return nil, err
    end
    identities[path] = { dev = stat.dev, ino = stat.ino, type = stat.type }
  end
  return { action = action, paths = paths, identities = identities }
end

local function check_source(cb, src)
  local stat, err = uv.fs_lstat(src)
  if not stat then
    return nil, err
  end
  local original = cb.identities[src]
  if original.dev ~= stat.dev or original.ino ~= stat.ino or original.type ~= stat.type then
    return nil, 'Source was replaced, select it again: ' .. src
  end
  return stat
end

local function available(path, reserved)
  if reserved[path] then
    return false
  end
  -- A dangling symlink still occupies its name.
  local stat, err, code = uv.fs_lstat(path)
  if stat then
    return false
  end
  if code ~= 'ENOENT' then
    return nil, err
  end
  return true
end

local function unique_dest(dst, reserved)
  local dir, base = vim.fs.dirname(dst), vim.fs.basename(dst)
  local stem, ext = base:match('^(.+)(%.[^.]+)$')
  for i = 1, 999 do
    local suffix = i == 1 and '-copy' or ('-copy-' .. i)
    local candidate = vim.fs.joinpath(dir, (stem or base) .. suffix .. (ext or ''))
    local free, err = available(candidate, reserved)
    if err then
      return nil, err
    end
    if free then
      return candidate
    end
  end
  return nil, 'No unused name for ' .. dst
end

-- A single conflict returns the proposed name for the rename prompt.
-- Re-run the entire check on the user's answer, including its parent path.
function M.plan(cb, dir, requested)
  if requested then
    local name = vim.fs.basename(requested)
    if name == '' or name == '.' or name == '..' then
      return nil, 'Invalid destination: ' .. requested
    end
    if not vim.startswith(requested, '/') then
      requested = vim.fs.joinpath(dir, requested)
    end
    dir = vim.fs.dirname(requested)
  end
  local real_dir, err = uv.fs_realpath(dir)
  if not real_dir then
    return nil, err
  end
  local parent, stat_err = uv.fs_stat(real_dir)
  if not parent then
    return nil, stat_err
  end
  if parent.type ~= 'directory' then
    return nil, 'Not a directory: ' .. dir
  end
  if not uv.fs_access(real_dir, 'WX') then
    return nil, 'Destination is not writable: ' .. dir
  end

  local plan, reserved = {}, {}
  for _, src in ipairs(cb.paths) do
    local stat, source_err = check_source(cb, src)
    if not stat then
      return nil, source_err
    end
    if stat.type == 'directory' then
      local real_src, resolve_err = uv.fs_realpath(src)
      if not real_src then
        return nil, resolve_err
      end
      if inside(dir, src) or inside(real_dir, real_src) then
        return nil, 'Cannot paste a directory into itself or a subdirectory: ' .. src .. ' → ' .. dir
      end
    elseif stat.type == 'link' and inside(dir, src) then
      return nil, 'Cannot paste a symbolic link into itself: ' .. src
    end

    local dst = requested or vim.fs.joinpath(dir, vim.fs.basename(src))
    local free, dest_err = available(dst, reserved)
    if dest_err then
      return nil, dest_err
    end
    if not free then
      if requested then
        return nil, 'Target already exists: ' .. dst
      end
      if #cb.paths == 1 then
        return nil, nil, dst
      end
      if cb.action == 'move' and uv.fs_realpath(vim.fs.dirname(src)) == real_dir then
        return nil, 'Already in the destination directory: ' .. src
      end
      dst, dest_err = unique_dest(dst, reserved)
      if not dst then
        return nil, dest_err
      end
    end
    reserved[dst] = true
    plan[#plan + 1] = { src = src, dst = dst, renamed = not free }
  end
  plan.parent = parent
  return plan
end

function M.execute(cb, plan)
  local renamed = 0
  for i, item in ipairs(plan) do
    local src, dst = item.src, item.dst
    local parent, parent_err = uv.fs_stat(vim.fs.dirname(dst))
    if not parent or parent.dev ~= plan.parent.dev or parent.ino ~= plan.parent.ino then
      return i - 1, parent_err or ('Destination directory changed: ' .. vim.fs.dirname(dst))
    end
    local ok, err = check_source(cb, src)
    if ok then
      ok, err = publish[cb.action](src, dst)
    end
    if not ok then
      local reason = err and err ~= '' and vim.trim(err) or 'Operation failed'
      return i - 1, ('%s → %s\n%s'):format(src, dst, reason)
    end
    if item.renamed then
      renamed = renamed + 1
    end
    if cb.action == 'move' then
      buffers.rename_buffers(src, dst)
    end
  end
  return #plan, nil, renamed
end

return M
