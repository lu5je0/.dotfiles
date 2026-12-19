-- Action layer: ordering (plan_actions) and filesystem execution
-- (execute_actions) for the create/delete/move/copy lists produced by
-- model.diff(). Knows nothing about buffers or the working tree.
local fmt = require('lu5je0.ext.sidebar.sources.files.fs-edit.format')
local safety = require('lu5je0.ext.sidebar.sources.files.fs-edit.safety')
local publish = require('lu5je0.ext.sidebar.sources.files.fs-edit.publish')
local core_buffers = require('lu5je0.core.buffers')

local M = {}

-- re-exports for tests and callers that only need the text format
M.PLACEHOLDER = fmt.PLACEHOLDER
M.parse_line = fmt.parse_line

local function has_trash()
  return vim.fn.executable('q-trash') == 1
end
M.has_trash = has_trash

local function trash(abs_paths)
  local cmd = { 'q-trash', 'rm', '-rf' }
  vim.list_extend(cmd, abs_paths)
  local result = vim.system(cmd):wait()
  return result.code == 0
end

local function close_bufs_under(abs_path)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local buf_path = vim.api.nvim_buf_get_name(buf)
    if buf_path == abs_path or vim.startswith(buf_path, abs_path .. '/') then
      if vim.api.nvim_buf_is_valid(buf) then
        vim.api.nvim_buf_delete(buf, { force = true })
      end
    end
  end
end

local function rename_bufs(old_path, new_path)
  core_buffers.rename_buffers(old_path, new_path)
end

function M.add_implicit_creates(actions, root_dir)
  local existing_dirs = { [root_dir] = true }
  for _, a in ipairs(actions) do
    if a.name == 'create' and vim.endswith(a.dst, '/') then
      existing_dirs[a.dst:sub(1, -2)] = true
    elseif a.name == 'move' or a.name == 'copy' then
      existing_dirs[a.dst] = true
    end
  end
  local added = {}
  for _, a in ipairs(actions) do
    if (a.name == 'move' or a.name == 'copy') and a.dst then
      local parent = vim.fs.dirname(a.dst)
      while parent and parent ~= root_dir and not existing_dirs[parent] do
        if not vim.uv.fs_stat(parent) then
          added[parent] = true
        end
        existing_dirs[parent] = true
        parent = vim.fs.dirname(parent)
      end
    end
  end
  for dir in pairs(added) do
    table.insert(actions, { name = 'create', dst = dir .. '/' })
  end
end

local function strip_trailing_slash(p)
  if vim.endswith(p, '/') then return p:sub(1, -2) end
  return p
end

function M.plan_actions(actions)
  local function strip(p) return strip_trailing_slash(p) end
  -- Each destination has one writer. Follow those edges backwards through
  -- consumed names. A swap may include a copy when its source also moves
  -- to a third location. Stage that source once for both reads.
  local writer, mover, visited, staged = {}, {}, {}, {}
  for _, a in ipairs(actions) do
    if a.name == 'move' or a.name == 'copy' then writer[strip(a.dst)] = a end
    if a.name == 'move' then mover[strip(a.src)] = a end
  end
  for i, a in ipairs(actions) do
    if (a.name == 'move' or a.name == 'copy') and not visited[a] then
      local edge = a
      while edge and not visited[edge] do
        visited[edge] = i
        local src = strip(edge.src)
        edge = mover[src] and writer[src]
      end
      if edge and visited[edge] == i and strip(edge.src) ~= strip(edge.dst) then
        local src = strip(edge.src)
        local move = mover[src]
        local tmp = src .. '.fs-edit-swap-' .. i
        local stage = { name = 'move', src = src, dst = tmp, _provides_tmp = tmp, _moved_parent = move._moved_parent }
        staged[move], staged[edge] = stage, stage
      end
    end
  end
  local expanded = {}
  for _, a in ipairs(actions) do
    local stage = staged[a]
    if stage then
      if a.name == 'move' then expanded[#expanded + 1] = stage end
      expanded[#expanded + 1] = { name = a.name, src = stage.dst, dst = a.dst, _after_action = stage, _moved_parent = a._moved_parent }
    else
      expanded[#expanded + 1] = a
    end
  end

  local nodes = {}
  for _, a in ipairs(expanded) do
    local reads, consumes, writes = nil, nil, nil
    if a.name == 'create' then
      writes = strip(a.dst)
    elseif a.name == 'delete' then
      reads = a.src
      consumes = a.src
    elseif a.name == 'move' then
      reads = strip(a.src)
      consumes = strip(a.src)
      writes = strip(a.dst)
    elseif a.name == 'copy' then
      reads = strip(a.src)
      writes = strip(a.dst)
    end
    nodes[#nodes + 1] = { action = a, reads = reads, consumes = consumes, writes = writes }
  end

  local function covers(ancestor, descendant)
    if not ancestor or not descendant then return false end
    return descendant == ancestor or vim.startswith(descendant, ancestor .. '/')
  end
  local function strict_ancestor(ancestor, descendant)
    if not ancestor or not descendant then return false end
    return descendant ~= ancestor and vim.startswith(descendant, ancestor .. '/')
  end

  local n = #nodes
  local indeg = {}
  local edges = {}
  for i = 1, n do indeg[i] = 0; edges[i] = {} end

  local function add_edge(i, j)
    if i == j then return end
    for _, k in ipairs(edges[i]) do if k == j then return end end
    edges[i][#edges[i] + 1] = j
    indeg[j] = indeg[j] + 1
  end

  for i = 1, n do
    for j = 1, n do
      if i ~= j then
        local a, b = nodes[i], nodes[j]
        -- During a directory swap a child reads the incoming directory,
        -- not the one that is vacating the same path.
        if covers(b.consumes, a.reads) and not covers(b.consumes, a.action._moved_parent) then
          add_edge(i, j)
        end
        -- A bulk copy reads the original subtree, before any edits inside it.
        if a.action.name == 'copy' and (strict_ancestor(a.reads, b.writes) or strict_ancestor(a.reads, b.consumes)) then
          add_edge(i, j)
        end
        if a.writes and b.writes and strict_ancestor(a.writes, b.writes) then
          add_edge(i, j)
        end
        if a.writes and b.reads and strict_ancestor(a.writes, b.reads) then
          add_edge(i, j)
        end
        -- Consumer runs before the writer that clobbers the consumed path:
        -- move/delete free a path (or subtree) before a create/move/copy
        -- writes into it. Covers delete->create and move->create at equal
        -- paths (rename + recreate would otherwise truncate the source).
        -- Exceptions: (1) cycle staging writes a temp name that its own
        -- stage2 consumes; that pair must run writer-first. (2) a writer
        -- whose read source is inside the consumed subtree operates in the
        -- pre-consumption world (child move under a renamed parent); rule 1
        -- already orders it before the consumer.
        if a.consumes and b.writes and covers(a.consumes, b.writes)
          and not (b.reads and covers(a.consumes, b.reads))
          and b.action._provides_tmp ~= a.consumes then
          add_edge(i, j)
        end
        if b.action._after_action and a.action == b.action._after_action then
          add_edge(i, j)
        end
      end
    end
  end

  local queue = {}
  for i = 1, n do
    if indeg[i] == 0 then queue[#queue + 1] = i end
  end
  local ordered = {}
  local head = 1
  while head <= #queue do
    local i = queue[head]; head = head + 1
    ordered[#ordered + 1] = nodes[i].action
    for _, j in ipairs(edges[i]) do
      indeg[j] = indeg[j] - 1
      if indeg[j] == 0 then queue[#queue + 1] = j end
    end
  end

  if #ordered ~= n then
    return nil, 'dependency cycle detected'
  end

  return ordered
end

local function same_entry(a, b)
  return a and b and a.ino and a.dev == b.dev and a.ino == b.ino
end

-- A moved relative symlink may now point at an unrelated tree. Check
-- ancestors of affected reads and writes, never dereference the leaf.
local function redirected(ordered, i, path)
  for parent in vim.fs.parents(path) do
    local old = safety.before(ordered, i, parent, true)
    if not old or old == parent then break end
    local link = vim.uv.fs_readlink(old)
    if link then
      local target = link:sub(1, 1) == '/' and link or vim.fs.dirname(parent) .. '/' .. link
      local original = safety.before(ordered, i, vim.fs.normalize(target, { expand_env = false }), true)
      if not original or not same_entry(vim.uv.fs_stat(old), vim.uv.fs_stat(original)) then return true end
    end
  end
  return false
end

local function stat_before(ordered, i, path)
  local origin, kind = safety.before(ordered, i, path)
  if kind then return { type = kind } end
  if origin then return vim.uv.fs_lstat(origin), origin ~= path and redirected(ordered, i, path) end
end

local function case_rename(action, src, dst)
  return action.name == 'move' and action.src:lower() == action.dst:lower()
    and same_entry(src, dst)
end

function M.detect_conflicts(ordered)
  local conflicts, missing = {}, {}
  for i, action in ipairs(ordered) do
    local src, changed
    if action.src then
      src, changed = stat_before(ordered, i, action.src)
      if changed or not src then conflicts[action] = true end
      if not src then missing[action] = true end
    end
    if action.dst then
      local path = strip_trailing_slash(action.dst)
      local dst, redirected_dst = stat_before(ordered, i, path)
      local mkdir = action.name == 'create' and vim.endswith(action.dst, '/')
      if redirected_dst or (dst and not (mkdir and dst.type == 'directory') and not case_rename(action, src, dst)) then
        conflicts[action] = true
      end
    end
  end
  return conflicts, missing
end

function M.execute_actions(actions, verify)
  local ordered, plan_err = M.plan_actions(actions)
  if not ordered then
    vim.notify('fs-edit: save aborted: ' .. plan_err .. '. Split the operation into smaller saves.', vim.log.levels.ERROR)
    return false
  end
  local conflicts = M.detect_conflicts(ordered)
  if next(conflicts) then
    vim.notify('fs-edit: save aborted: destination exists, source missing or symlink target changed', vim.log.levels.ERROR)
    return false
  end
  if verify then
    local ok, err = verify(ordered)
    if not ok then
      vim.notify('fs-edit: save aborted: ' .. err, vim.log.levels.ERROR)
      return false
    end
  end
  local function strip(p) return strip_trailing_slash(p) end

  local i = 1
  local n = #ordered
  while i <= n do
    local action = ordered[i]
    if action.name == 'move' or action.name == 'copy' then
      local dst = vim.uv.fs_lstat(action.dst)
      if dst and not case_rename(action, vim.uv.fs_lstat(action.src), dst) then
        vim.notify('fs-edit: destination exists: ' .. action.dst, vim.log.levels.ERROR)
        return false
      end
    end
    if action.name == 'create' then
      if vim.endswith(action.dst, '/') then
        if vim.fn.mkdir(action.dst:sub(1, -2), 'p') == 0 then
          vim.notify('fs-edit: mkdir failed: ' .. action.dst, vim.log.levels.ERROR)
          return false
        end
      else
        local parent = vim.fs.dirname(action.dst)
        vim.fn.mkdir(parent, 'p')
        local fd = vim.uv.fs_open(action.dst, 'wx', 420)
        if fd then
          vim.uv.fs_close(fd)
        else
          vim.notify('fs-edit: create failed: ' .. action.dst, vim.log.levels.ERROR)
          return false
        end
      end
      i = i + 1
    elseif action.name == 'delete' then
      -- Coalesce a run of consecutive deletes into one q-trash spawn.
      -- Pure deletes have no ordering constraint among themselves, so
      -- batching is safe; we never merge across create/move/copy.
      local batch = {}
      while i <= n and ordered[i].name == 'delete' do
        table.insert(batch, ordered[i].src)
        i = i + 1
      end
      if has_trash() then
        if not trash(batch) then
          vim.notify('fs-edit: trash failed: ' .. table.concat(batch, ', '), vim.log.levels.ERROR)
          return false
        end
      else
        for _, src in ipairs(batch) do
          if vim.fn.delete(src, 'rf') ~= 0 then
            vim.notify('fs-edit: delete failed: ' .. src, vim.log.levels.ERROR)
            return false
          end
        end
      end
      for _, src in ipairs(batch) do
        close_bufs_under(src)
      end
    elseif action.name == 'move' then
      local src = strip(action.src)
      local dst = strip(action.dst)
      local new_parent = vim.fs.dirname(dst)
      if not vim.uv.fs_stat(new_parent) then
        vim.fn.mkdir(new_parent, 'p')
      end
      local ok, err = publish.move(src, dst)
      if ok then
        rename_bufs(src, dst)
      else
        vim.notify('fs-edit: move failed: ' .. tostring(err), vim.log.levels.ERROR)
        return false
      end
      i = i + 1
    elseif action.name == 'copy' then
      local src = strip(action.src)
      local dst = strip(action.dst)
      local new_parent = vim.fs.dirname(dst)
      if not vim.uv.fs_stat(new_parent) then
        vim.fn.mkdir(new_parent, 'p')
      end
      local ok, err = publish.copy(src, dst)
      if not ok then
        vim.notify('fs-edit: copy failed: ' .. tostring(err), vim.log.levels.ERROR)
        return false
      end
      i = i + 1
    else
      i = i + 1
    end
  end
  return true
end

function M.format_action(action, root_dir)
  local function rel(path)
    if vim.startswith(path, root_dir .. '/') then
      return path:sub(#root_dir + 2)
    end
    return path
  end
  local label, detail
  if action.name == 'create' then
    label = 'CREATE'
    detail = rel(action.dst)
  elseif action.name == 'delete' then
    label = has_trash() and ' TRASH' or 'DELETE'
    detail = rel(action.src)
  elseif action.name == 'move' then
    label = '  MOVE'
    detail = rel(action.src) .. ' -> ' .. rel(action.dst)
  elseif action.name == 'copy' then
    label = '  COPY'
    detail = rel(action.src) .. ' -> ' .. rel(action.dst)
  else
    label = action.name:upper()
    detail = '?'
  end
  return label .. ' ' .. detail, label
end

function M.sort_actions(actions)
  return M.plan_actions(actions)
end

return M
