-- Backwards query over a concrete, ordered plan. No filesystem access here.
-- Returns a path in the original snapshot, a creation kind, or neither if
-- the entry was consumed. For an old directory, mkdir -p preserves identity.
local M = {}

local function covers(parent, path)
  return path == parent or vim.startswith(path, parent .. '/')
end

function M.before(ordered, i, path, preserve, opaque_origin)
  for j = i - 1, 1, -1 do
    local a = ordered[j]
    if a.name == 'create' then
      if a.dst == path then return nil, 'file' end
      if not preserve and a.dst == path .. '/' then return nil, 'directory' end
    elseif a.dst and covers(a.dst, path) then
      path = a.src .. path:sub(#a.dst + 1)
    elseif a.name ~= 'copy' then
      if covers(a.src, path) then return nil end
      -- A child brought in by this plan may itself be edited. Protect
      -- only entries carried from the unopened directory at this suffix.
      if opaque_origin and covers(path, a.src) then
        local child = M.before(ordered, j, a.src, true)
        if child == opaque_origin .. a.src:sub(#path + 1) then return nil end
      end
    end
  end
  return path
end

-- Check the user-visible postcondition independently of the diff's choices
-- of move versus copy, parent projection, staging names and action order.
function M.verify(model, ordered)
  -- A plan must never invent a deletion outside the tracked snapshot.
  for i, action in ipairs(ordered) do
    if action.name == 'delete' then
      local origin = M.before(ordered, i, action.src, true)
      local entry = model.disk[model.by_path[origin]]
      if not entry or not entry.tracked then return false, 'untracked deletion: ' .. action.src end
    end
  end
  local last = #ordered + 1
  local function walk(children, parent)
    for _, node in ipairs(children) do
      local path = parent .. '/' .. node.name
      local dir = node.type == 'directory'
      local source = model.disk[node.origin or node.id]
      local materialized = dir and node.kind == 'copy' and node.loaded
      if node.kind == 'ghost' then
        return false, 'unknown entry: ' .. path
      elseif node.kind == 'create' or materialized then
        local origin, kind = M.before(ordered, last, path)
        local kept = materialized and source and origin == source.path
        if not kept and kind ~= node.type then return false, 'missing creation: ' .. path end
      else
        local opaque_origin = dir and not node.loaded and source and source.path
        local origin = M.before(ordered, last, path, true, opaque_origin)
        if not source or origin ~= source.path then return false, 'wrong source for ' .. path end
      end
      if #node.children > 0 then
        local ok, err = walk(node.children, path)
        if not ok then return false, err end
      end
    end
    return true
  end
  return walk(model.root.children, model.root_dir)
end

return M
