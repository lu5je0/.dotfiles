-- Execute the verified order. Undo records live only for this synchronous save.
local guard = require('lu5je0.ext.sidebar.sources.files.fs-edit.guard')
local publish = require('lu5je0.ext.sidebar.sources.files.fs-edit.publish')
local pu = require('lu5je0.ext.sidebar.sources.files.fs-edit.path_util')
local uv = vim.uv
local M = {}

local function check(path, expected, follow)
  local stat = (follow and uv.fs_stat or uv.fs_lstat)(path)
  if not stat or (expected and not guard.matches(expected, stat)) then
    error('entry changed or missing: ' .. path, 0)
  end
  return stat
end

-- Only remove our own unmodified creations on rollback. Inspect a copied
-- tree while still private so a later arrival cannot enter this manifest.
local function manifest(path)
  local stat = assert(uv.fs_lstat(path))
  local result = guard.identity(stat)
  if stat.type == 'directory' then
    local handle = assert(uv.fs_scandir(path))
    result.children = {}
    while true do
      local name = uv.fs_scandir_next(handle)
      if not name then
        break
      end
      result.children[name] = manifest(path .. '/' .. name)
    end
  else
    result.size, result.mtime = stat.size, stat.mtime
  end
  return result
end

-- Remove only recorded names. An extra child makes rmdir fail safely.
local function discard(path, record)
  check(path, record)
  if record.children then
    for name, child in pairs(record.children) do
      discard(path .. '/' .. name, child)
    end
    assert(uv.fs_rmdir(path))
  else
    assert(uv.fs_unlink(path))
  end
end

local function rollback(journal)
  for i = #journal, 1, -1 do
    local entry = journal[i]
    local path = entry.path
    check(path, entry.identity)
    if entry.restore then
      local ok, err = publish.exclusive(path, entry.restore)
      if not ok then
        error('kept ' .. path .. ': ' .. err, 0)
      end
    elseif entry.mkdir then
      assert(uv.fs_rmdir(path))
      entry.removed = true
    else
      if not vim.deep_equal(entry.identity, manifest(path)) then
        error('modified since creation: ' .. path, 0)
      end
      discard(path, entry.identity)
    end
  end
end

local function mkdir(journal, path)
  local stat = uv.fs_stat(path)
  if stat then
    assert(stat.type == 'directory', 'not a directory: ' .. path)
    return
  end
  local parent = vim.fs.dirname(path)
  assert(parent ~= path, 'missing root: ' .. path)
  mkdir(journal, parent)
  assert(uv.fs_mkdir(path, 493))
  journal[#journal + 1] = { path = path, mkdir = true, identity = guard.identity(assert(uv.fs_lstat(path))) }
end

local function copy(journal, src, dst)
  local identity
  local ok, err = publish.copy(src, dst, function(staged)
    identity = manifest(staged)
  end)
  assert(ok, err)
  journal[#journal + 1] = { path = dst, identity = identity }
end

local function move(journal, src, dst, identity)
  local ok, err, code = publish.exclusive(src, dst)
  if not ok then
    if code == publish.EXDEV then
      return false
    end
    error(err, 0)
  end
  journal[#journal + 1] = { path = dst, restore = src, identity = identity }
  check(dst, identity)
  return true
end

-- If a later step needs this name, move it aside on the same volume.
-- Keep ordinary trash operations at their original path for put-back.
local function remove(tx, i, src, identity, cross_device)
  local parent = vim.fs.dirname(src)
  local stage = cross_device or not tx.trash
  for j = i + 1, #tx.plan do
    local other = tx.plan[j]
    for _, field in ipairs { 'src', 'dst' } do
      local path = other[field]
      if path and (pu.inside(src, path) or pu.inside(path, src)) then
        stage = true
        if pu.inside(parent, path) then
          parent = vim.fs.dirname(pu.strip_slash(path))
        end
      end
    end
  end
  local path = src
  if stage then
    local temp = assert(uv.fs_mkdtemp(parent .. '/.fs-edit-undo-XXXXXX'))
    -- Journal the container too: its parent may itself need to move back.
    local container = { path = temp, mkdir = true, identity = guard.identity(assert(uv.fs_lstat(temp))) }
    tx.journal[#tx.journal + 1] = container
    tx.temps[#tx.temps + 1] = container
    path = temp .. '/' .. vim.fs.basename(src)
    assert(move(tx.journal, src, path, identity), 'cannot stage across devices: ' .. src)
  end
  tx.pending[#tx.pending + 1] = { path = path, identity = identity, trash = tx.trash and not cross_device }
end

-- A copied subtree (including a cross-device move) and a freshly built
-- directory acquire new inodes. Follow prior renames back to the journal
-- record that published this path, falling back to the editor snapshot.
local function expected_at(journal, path, initial)
  for j = #journal, 1, -1 do
    local entry = journal[j]
    if pu.inside(path, entry.path) then
      local suffix = path:sub(#entry.path + 1)
      if entry.restore then
        path = entry.restore .. suffix
      else
        local identity = entry.identity
        for part in suffix:gmatch('[^/]+') do
          identity = identity.children and identity.children[part]
          if not identity then
            return initial
          end
        end
        return identity
      end
    end
  end
  return initial
end

local function apply(tx, i, action, expected)
  local src, dst = pu.strip_slash(action.src), pu.strip_slash(action.dst)
  local function check_parent(path, initial)
    if not path then
      return
    end
    local parent = vim.fs.dirname(path)
    local id = expected_at(tx.journal, parent, initial)
    if id then
      check(parent, id, true)
    end
  end
  check_parent(src, expected.src_parent)
  check_parent(dst, expected.dst_parent)
  local identity = src and guard.identity(check(src, expected_at(tx.journal, src, expected.source)))
  if action.name == 'delete' then
    remove(tx, i, src, identity)
    return
  end
  mkdir(tx.journal, vim.fs.dirname(dst))
  if action.name == 'create' then
    if dst ~= action.dst then
      mkdir(tx.journal, dst)
    else
      local fd = assert(uv.fs_open(dst, 'wx', 420))
      local stat = uv.fs_fstat(fd)
      assert(uv.fs_close(fd))
      local created = guard.identity(assert(stat))
      created.size, created.mtime = stat.size, stat.mtime
      tx.journal[#tx.journal + 1] = { path = dst, identity = created }
    end
  else
    local existing = uv.fs_lstat(dst)
    if existing and not (action.name == 'move' and src:lower() == dst:lower() and guard.matches(identity, existing)) then
      error('destination exists: ' .. dst, 0)
    end
    if action.name == 'copy' then
      copy(tx.journal, src, dst)
    elseif not move(tx.journal, src, dst, identity) then
      copy(tx.journal, src, dst)
      remove(tx, i, src, identity, true)
    end
  end
end

local function commit(tx)
  local cmd = { 'q-trash', 'rm', '-rf' }
  for _, entry in ipairs(tx.pending) do
    check(entry.path, entry.identity)
    if entry.trash then
      cmd[#cmd + 1] = entry.path
    end
  end
  if #cmd > 3 then
    local result = vim.system(cmd):wait()
    if result.code ~= 0 then
      for _, entry in ipairs(tx.pending) do
        if entry.trash and not guard.matches(entry.identity, uv.fs_lstat(entry.path)) then
          tx.irreversible = true
        end
      end
      error('trash failed: ' .. (result.stderr or ''), 0)
    end
    tx.irreversible = true
  end
  for _, entry in ipairs(tx.pending) do
    if not entry.trash then
      check(entry.path, entry.identity)
      tx.irreversible = true
      assert(vim.fn.delete(entry.path, 'rf') == 0, 'cleanup failed: ' .. entry.path)
    end
  end
end

function M.run(ordered, checks, trash)
  local tx = { plan = ordered, trash = trash, journal = {}, temps = {}, pending = {} }
  local step = 'save'
  local ok, err = pcall(function()
    for i, action in ipairs(ordered) do
      step = action.name
      apply(tx, i, action, checks and checks[i] or {})
    end
    step = 'finalization'
    commit(tx)
  end)
  if not ok then
    err = step .. ' failed: ' .. tostring(err)
    if tx.irreversible then
      err = err .. '. Cleanup incomplete, check trash and remaining paths before reloading.'
    else
      local restored, why = pcall(rollback, tx.journal)
      if not restored then
        err = err .. '. Rollback incomplete: ' .. tostring(why)
      end
    end
  end
  for _, temp in ipairs(tx.temps) do
    if not temp.removed and not (guard.matches(temp.identity, uv.fs_lstat(temp.path)) and uv.fs_rmdir(temp.path)) then
      err = (err or '') .. ' Recovery directory: ' .. temp.path
    end
  end
  return ok, err
end

return M
