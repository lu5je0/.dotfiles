local M = {}
local uv = vim.uv

local function git(root, args, env, stdin)
  local cmd = vim.list_extend({ 'git', '--literal-pathspecs' }, args)
  local result = vim.system(cmd, { cwd = root, env = env, stdin = stdin }):wait()
  if result.code ~= 0 then
    error(vim.trim(result.stderr or 'Git index operation failed'), 0)
  end
  return result.stdout or ''
end

-- All comparisons and edits use the same locked copy. Publish it only after
-- Git has completed every step, including restoring extended entry flags.
local function edit(root, fn)
  local path = git(root, { 'rev-parse', '--path-format=absolute', '--git-path', 'index' }):gsub('\n$', '')
  local lock = path .. '.lock'
  local dir = vim.fn.tempname()
  assert(uv.fs_mkdir(dir, 448))
  local acquired = false
  local ok, value = pcall(function()
    local fd, open_err, open_code = uv.fs_open(lock, 'wx', 438)
    if not fd then
      error(open_code == 'EEXIST' and ('Git index is locked: ' .. lock) or open_err, 0)
    end
    acquired = true
    assert(uv.fs_close(fd))
    local copy = dir .. '/index'
    local stat, err, code = uv.fs_stat(path)
    if stat then
      assert(uv.fs_copyfile(path, copy))
    elseif code ~= 'ENOENT' then
      error(err)
    end
    local result = fn({ GIT_INDEX_FILE = copy }, dir)
    assert(uv.fs_copyfile(copy, lock))
    assert(uv.fs_rename(lock, path))
    acquired = false
    return result
  end)
  if acquired then
    uv.fs_unlink(lock)
  end
  vim.fn.delete(dir, 'rf')
  if not ok then
    error(value, 0)
  end
  return value
end

-- Adding a nested path can evict a file at any ancestor from the index.
-- Only widen the snapshot to ancestors that actually have an index entry.
local function snapshot_paths(root, paths, env)
  local parents = {}
  for _, path in ipairs(paths) do
    for slash in path:gmatch('()/') do
      parents[path:sub(1, slash - 1)] = true
    end
  end
  for _, path in ipairs(paths) do parents[path] = nil end
  if not next(parents) then return paths end

  local raw = git(root, vim.list_extend({ 'ls-files', '-z', '--deduplicate', '--' }, vim.tbl_keys(parents)), env)
  local scope = vim.list_slice(paths)
  for path in raw:gmatch('[^%z]+') do
    if parents[path] then table.insert(scope, path) end
  end
  return scope
end

local function snapshot(root, paths, env)
  local raw = git(root, vim.list_extend({ 'ls-files', '--stage', '--debug', '-z', '--' }, paths), env)
  local result = { records = {}, intent = {}, skip = {}, assume = {} }
  local pos = 1
  while pos <= #raw do
    local nul = assert(raw:find('\0', pos, true))
    local record = raw:sub(pos, nul - 1)
    local mode, path = record:match('^(%d+) %x+ %d+\t(.+)$')
    assert(path, 'Invalid index record')
    local _, last, hex = raw:find('flags: (%x+)\n', nul + 1)
    -- --stage alone cannot distinguish an intent-to-add entry from a staged
    -- empty file. Keep persistent flags, ignoring Git's changing stat cache.
    local flags = assert(hex and tonumber(hex, 16), 'Invalid index flags')
    pos = last + 1
    if bit.band(flags, 0x20000000) ~= 0 then
      result.intent[path] = mode
    else
      table.insert(result.records, record .. '\0')
    end
    if bit.band(flags, 0x40000000) ~= 0 then
      table.insert(result.skip, path)
    end
    if bit.band(flags, 0x8000) ~= 0 then
      table.insert(result.assume, path)
    end
  end
  return result
end

function M.change(root, paths, args)
  return edit(root, function(env)
    local scope = snapshot_paths(root, paths, env)
    local before = snapshot(root, scope, env)
    git(root, vim.list_extend(args, paths), env)
    return { type = 'index', paths = paths, scope = scope, before = before, after = snapshot(root, scope, env) }
  end)
end

local function restore_intent(root, intent, env, dir)
  -- add -N derives the entry mode from the worktree. Supply placeholders so
  -- an edited, deleted or retyped live file has no bearing on undo.
  local tree = dir .. '/worktree'
  local paths = vim.tbl_keys(intent)
  for _, path in ipairs(paths) do
    local file = tree .. '/' .. path
    vim.fn.mkdir(vim.fs.dirname(file), 'p')
    if intent[path] == '120000' then
      assert(uv.fs_symlink('target', file))
    else
      local fd = assert(uv.fs_open(file, 'wx', 384))
      assert(uv.fs_close(fd))
      assert(uv.fs_chmod(file, intent[path] == '100755' and 493 or 420))
    end
  end
  git(root, vim.list_extend({ '--work-tree=' .. tree, '-c', 'core.filemode=true', '-c', 'core.symlinks=true', 'add', '--intent-to-add', '--force', '--' }, paths), env)
end

local function check_blobs(root, records, env)
  local blobs = {}
  for _, record in ipairs(records) do
    local mode, id = record:match('^(%d+) (%x+) ')
    -- A gitlink points into the submodule's object database.
    if mode ~= '160000' then blobs[id] = true end
  end
  local ids = vim.tbl_keys(blobs)
  if #ids == 0 then return end
  local raw = git(root, { 'cat-file', '--batch-check=%(objecttype)' }, env, table.concat(ids, '\n') .. '\n')
  local types = vim.split(raw, '\n', { plain = true })
  for i, id in ipairs(ids) do
    if types[i] ~= 'blob' then error('Missing index blob: ' .. id, 0) end
  end
end

function M.restore(root, op, from, to)
  edit(root, function(env, dir)
    local scope = snapshot_paths(root, op.scope or op.paths, env)
    local current = snapshot(root, scope, env)
    if not vim.deep_equal(current, op[from]) then
      error('Index changed since operation', 0)
    end
    local target = op[to]
    check_blobs(root, target.records, env)
    local input = {}
    -- Clear all stages first, including paths absent from the target snapshot.
    local raw = git(root, vim.list_extend({ 'ls-files', '--stage', '-z', '--' }, scope), env)
    input[1] = raw:gsub('%d+ ([^%z]+%z)', '0 %1')
    vim.list_extend(input, target.records)
    git(root, { 'update-index', '-z', '--index-info' }, env, table.concat(input))
    if next(target.intent) then
      restore_intent(root, target.intent, env, dir)
    end
    for flag, paths in pairs { ['--skip-worktree'] = target.skip, ['--assume-unchanged'] = target.assume } do
      if #paths > 0 then
        git(root, vim.list_extend({ 'update-index', flag, '--' }, paths), env)
      end
    end
  end)
end

return M
