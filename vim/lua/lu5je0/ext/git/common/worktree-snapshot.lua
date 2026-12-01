local M = {}
local uv = vim.uv

local function git(root, args, stdin)
  local result = vim.system(vim.list_extend({ 'git' }, args), { cwd = root, stdin = stdin }):wait()
  if result.code ~= 0 then
    error(vim.trim(result.stderr or 'Git file operation failed'), 0)
  end
  return result.stdout or ''
end

local function lstat(path)
  local stat, err, code = uv.fs_lstat(path)
  if not stat and code ~= 'ENOENT' then
    error(err, 0)
  end
  return stat
end

local function check_parents(root, path)
  local dir = root
  for component in path:gmatch('([^/]+)/') do
    dir = dir .. '/' .. component
    local stat = lstat(dir)
    if stat and stat.type ~= 'directory' then
      error('Not a directory: ' .. dir, 0)
    end
  end
end

local function capture(root, tree, paths, write)
  local snapshots, stats, files, absolute = {}, {}, {}, {}
  for _, path in ipairs(paths) do
    check_parents(tree, path)
    local full = tree .. '/' .. path
    local stat = lstat(full)
    stats[path] = stat or false
    if not stat then
      snapshots[path] = false
    elseif stat.type == 'link' then
      snapshots[path] = { link = assert(uv.fs_readlink(full)) }
    elseif stat.type == 'file' then
      snapshots[path] = { mode = bit.band(stat.mode, 4095) }
      table.insert(files, path)
      table.insert(absolute, full)
    else
      error('Cannot discard ' .. stat.type .. ': ' .. path, 0)
    end
  end
  if #files > 0 then
    local args = { 'hash-object', '--no-filters' }
    if write then
      table.insert(args, '-w')
    end
    table.insert(args, '--')
    local hashes = vim.split(git(root, vim.list_extend(args, absolute)), '\n', { trimempty = true })
    assert(#hashes == #files, 'Missing worktree blobs')
    for i, path in ipairs(files) do
      snapshots[path].blob = hashes[i]
    end
  end
  return snapshots, stats
end

function M.plan_discard(root, tracked, untracked, staged)
  local paths = vim.list_extend(vim.list_slice(tracked), untracked)
  local selected = vim.list_extend(vim.list_slice(paths), staged)
  local args = vim.list_extend({ '--literal-pathspecs', 'ls-files', '--stage', '-z', '--' }, selected)
  local indexed = {}
  for stage, path in git(root, args):gmatch('%d+ %x+ (%d+)\t([^%z]+)%z') do
    if stage ~= '0' then
      error('Unmerged path: ' .. path, 0)
    end
    indexed[path] = true
  end
  for _, path in ipairs(untracked) do
    if indexed[path] then
      error('File is now tracked: ' .. path, 0)
    end
  end
  local before = capture(root, root, paths, true)
  local after = {}
  if #tracked > 0 then
    -- Materialize the index in isolation. Checkout filters and conflict errors
    -- are resolved before touching either the real worktree or its index.
    local dir = vim.fn.tempname()
    assert(uv.fs_mkdir(dir, 448))
    local ok, result = pcall(function()
      git(root, { 'checkout-index', '--prefix=' .. dir .. '/', '--stdin', '-z' }, table.concat(tracked, '\0') .. '\0')
      local files = capture(root, dir, tracked, true)
      for _, path in ipairs(tracked) do
        assert(files[path], 'Missing index checkout: ' .. path)
      end
      return files
    end)
    vim.fn.delete(dir, 'rf')
    if not ok then
      error(result, 0)
    end
    after = result
  end
  local ops = {}
  for _, path in ipairs(paths) do
    local target = after[path] or false
    if not vim.deep_equal(before[path], target) then
      table.insert(ops, { type = 'file', path = path, before = before[path], after = target })
    end
  end
  return ops
end

-- Read all required blobs up front so an unavailable object cannot leave a
-- discard half-applied. Keep binary payloads separate from the history.
function M.prepare(root, ops, from, to)
  local paths, hashes = {}, {}
  for _, op in ipairs(ops) do
    if op.type == 'file' then
      table.insert(paths, op.path)
      if op[to] and op[to].blob then
        hashes[op[to].blob] = true
      end
    end
  end
  local current, stats = capture(root, root, paths, false)
  local links = {}
  for _, path in ipairs(paths) do
    local stat = stats[path]
    if stat and stat.nlink > 1 then
      local device = links[stat.dev] or {}
      links[stat.dev] = device
      if device[stat.ino] then
        error('Cannot change hard links in the same batch: ' .. device[stat.ino] .. ' and ' .. path, 0)
      end
      device[stat.ino] = path
    end
  end
  for _, op in ipairs(ops) do
    if op.type == 'file' and not vim.deep_equal(current[op.path], op[from]) then
      error('File changed since operation: ' .. op.path, 0)
    end
  end
  local blobs = {}
  local ids = vim.tbl_keys(hashes)
  if #ids > 0 then
    local raw = git(root, { 'cat-file', '--batch' }, table.concat(ids, '\n') .. '\n')
    local pos = 1
    for _, id in ipairs(ids) do
      local last = assert(raw:find('\n', pos, true))
      local sha, size = raw:sub(pos, last - 1):match('^(%x+) blob (%d+)$')
      assert(sha == id, 'Missing blob ' .. id)
      blobs[id] = raw:sub(last + 1, last + tonumber(size))
      pos = last + tonumber(size) + 2
    end
  end
  return { stats = stats, blobs = blobs }
end

local function check_destination(root, path, expected)
  check_parents(root, path)
  local stat = lstat(root .. '/' .. path)
  if not stat and not expected then
    return
  end
  if stat and expected and stat.dev == expected.dev and stat.ino == expected.ino and stat.mode == expected.mode and stat.size == expected.size and vim.deep_equal(stat.ctime, expected.ctime) then
    return
  end
  error('File changed since verification: ' .. path, 0)
end

function M.restore(root, op, to, prepared)
  check_destination(root, op.path, prepared.stats[op.path])
  local dest = root .. '/' .. op.path
  local target = op[to]
  if not target then
    assert(uv.fs_unlink(dest))
    return
  end
  local dir = vim.fs.dirname(dest)
  vim.fn.mkdir(dir, 'p')
  -- Replace the directory entry atomically, without following the old link
  -- or modifying other hard links to the old inode.
  local tmp = assert(uv.fs_mkdtemp(dir .. '/.sidebar-XXXXXX'))
  local file = tmp .. '/file'
  local ok, err = pcall(function()
    if target.link then
      assert(uv.fs_symlink(target.link, file))
    else
      local bytes = prepared.blobs[target.blob]
      local fd = assert(io.open(file, 'wb'))
      local written, write_err = fd:write(bytes)
      local closed, close_err = fd:close()
      assert(written, write_err)
      assert(closed, close_err)
      assert(uv.fs_chmod(file, target.mode))
    end
    check_destination(root, op.path, prepared.stats[op.path])
    assert(uv.fs_rename(file, dest))
  end)
  vim.fn.delete(tmp, 'rf')
  if not ok then
    error(err, 0)
  end
end

return M
