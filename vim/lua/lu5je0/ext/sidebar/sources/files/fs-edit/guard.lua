-- Bind the logical plan to the disk entries observed by the editor.
local safety = require('lu5je0.ext.sidebar.sources.files.fs-edit.safety')
local pu = require('lu5je0.ext.sidebar.sources.files.fs-edit.path_util')
local M = {}

function M.identity(stat)
  if not stat then
    return nil
  end
  return { dev = stat.dev, ino = stat.ino, type = stat.type, birth = stat.birthtime }
end

function M.matches(expected, stat)
  return expected ~= nil and stat ~= nil and expected.dev == stat.dev and expected.ino == stat.ino and expected.type == stat.type and vim.deep_equal(expected.birth, stat.birthtime)
end

-- Two names for a directory give two views of its children. A folded
-- ordinary directory protects its contents, an unopened link only itself.
-- Hard-linked ordinary files still have independently removable names.
local function directory_key(stat)
  return ('%.0f/%.0f'):format(stat.dev, stat.ino)
end

local function check_headers(model, ordered, deleted)
  local function walk(children, parent)
    for _, node in ipairs(children) do
      local path = parent .. '/' .. node.name
      if node.kind == 'create' and node.type == 'directory' then
        local old_parent = safety.before(ordered, #ordered + 1, parent, true)
        local id = old_parent and model.by_path[old_parent .. '/' .. node.name]
        local old = model.nodes[id]
        if old and deleted[id] and old.type == 'directory' and not old.expanded then
          local source = model.disk[id].path
          local handle = vim.uv.fs_scandir(source)
          if not handle or vim.uv.fs_scandir_next(handle) then
            return 'missing ID for nonempty folded directory: ' .. path .. '. Restore the original row or expand it first.'
          end
        end
      end
      local err = walk(node.children, path)
      if err then
        return err
      end
    end
  end
  return walk(model.root.children, model.root_dir)
end

function M.check(model, ordered)
  local valid, reason = safety.verify(model, ordered)
  if not valid then
    return false, reason
  end
  local root = model.root_dir
  if not M.matches(model.root_identity, vim.uv.fs_stat(root)) then
    return false, 'root changed: ' .. root
  end

  local views, checks, deleted, trees = {}, {}, {}, {}
  local real_root = vim.uv.fs_realpath(root)
  local link_ancestors = {}
  views[directory_key(model.root_identity)] = root
  for id, entry in pairs(model.disk) do
    if entry.directory and entry.identity and (entry.identity.type == 'directory' or (model.nodes[id] and model.nodes[id].loaded)) then
      local key = directory_key(entry.directory)
      views[key] = views[key] and true or entry.path
      if entry.identity.type == 'link' then
        -- The physical target may be several levels below a folded row.
        local target = vim.uv.fs_realpath(entry.path)
        if pu.inside(target, real_root) then
          views[key] = true
          for parent in vim.fs.parents(target) do
            if parent == real_root then
              break
            end
            link_ancestors[root .. parent:sub(#real_root + 1)] = true
          end
        end
      end
    end
  end

  local function ambiguous(entry)
    return entry.directory and views[directory_key(entry.directory)] == true
  end

  for i, action in ipairs(ordered) do
    local step = {}
    checks[i] = step
    for _, field in ipairs { 'src', 'dst' } do
      local path = pu.strip_slash(action[field])
      if path then
        for part in path:gmatch('[^/]+') do
          if part == '.' or part == '..' then
            return false, 'ambiguous path: ' .. path
          end
        end
        local parent = vim.fs.dirname(path)
        local origin = safety.before(ordered, i, parent, true)
        local parent_entry = origin and model.disk[model.by_path[origin]]
        if origin == root then
          step[field .. '_parent'] = model.root_identity
        elseif parent_entry then
          if not M.matches(parent_entry.directory, vim.uv.fs_stat(origin)) then
            return false, 'parent changed: ' .. origin
          end
          step[field .. '_parent'] = parent_entry.directory
        end
      end
    end
    if action.src then
      local origin = safety.before(ordered, i, action.src, true)
      local entry = model.disk[model.by_path[origin]]
      if not entry or not M.matches(entry.identity, vim.uv.fs_lstat(origin)) then
        return false, 'source changed: ' .. (origin or action.src) .. '. Reload before saving.'
      end
      step.source = entry.identity
      local id = model.by_path[origin]
      if entry.identity.type == 'directory' then
        trees[id] = true
      end
      if action.name ~= 'copy' then
        -- Unlinking a symlink does not touch its target. For edits through
        -- the link, check every ancestor including unloaded alternate views.
        if link_ancestors[origin] then
          return false, 'directory contains an open link target: ' .. origin
        end
        local current = entry.identity.type == 'directory' and id or entry.parent
        while current do
          if ambiguous(model.disk[current]) then
            return false, 'multiple paths to the same directory: ' .. origin
          end
          current = model.disk[current].parent
        end
      end
      if action.name == 'delete' then
        while id and not deleted[id] do
          deleted[id] = true
          id = model.disk[id].parent
        end
      end
    end
  end

  -- Whole-directory actions also consume the already observed children.
  -- Do not follow directory links inside a subtree being moved or removed.
  if next(trees) then
    for _, entry in pairs(model.disk) do
      local id = entry.parent
      while id do
        if trees[id] then
          if not M.matches(entry.identity, vim.uv.fs_lstat(entry.path)) then
            return false, 'child changed: ' .. entry.path
          end
          break
        end
        if model.disk[id].is_symlink then
          break
        end
        id = model.disk[id].parent
      end
    end
  end
  local err = check_headers(model, ordered, deleted)
  if err then
    return false, err
  end
  return true, nil, checks
end

return M
