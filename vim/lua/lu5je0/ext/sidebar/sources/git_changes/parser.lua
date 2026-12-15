-- Git status output → section trees (Changes / Staged / Unstaged / Untracked).
local state = require('lu5je0.ext.sidebar.state')
local M = {}

local _git_root_cache = {}

function M.git_root()
  local cwd = state.valid_cwd()
  if not cwd then return end
  local cached = _git_root_cache[cwd]
  if cached then
    -- A nearer repository can appear while cwd stays unchanged. Validate
    -- the path up to the cached root, including .git files in worktrees.
    local dir = cwd
    while dir do
      if vim.uv.fs_stat(dir .. '/.git') then
        _git_root_cache[cwd] = dir
        return dir
      end
      if dir == cached then break end
      dir = vim.fs.dirname(dir)
    end
  end
  local root = vim.fs.root(cwd, '.git') or cwd
  _git_root_cache[cwd] = root
  return root
end

function M.invalidate_root_cache()
  _git_root_cache = {}
end

--- Parse `git status --porcelain=v1 -z --untracked-files=all` into the
--- four sections plus a deduped `changes` section.
function M.parse(stdout)
  local staged, unstaged, untracked, changes = {}, {}, {}, {}
  local seen = {}

  if not stdout or stdout == '' then
    return { staged = staged, unstaged = unstaged, untracked = untracked, changes = changes }
  end

  local entries = vim.split(stdout, '\0', { trimempty = true })
  local i = 1
  while i <= #entries do
    local entry = entries[i]
    if #entry < 4 then i = i + 1; goto continue end
    local xy = entry:sub(1, 2)
    local path = entry:sub(4)
    local x, y = xy:sub(1, 1), xy:sub(2, 2)

    local old_path = nil
    if x == 'R' or x == 'C' then
      i = i + 1
      old_path = entries[i]
    end

    if xy == '!!' then i = i + 1; goto continue end

    if xy == '??' then
      untracked[#untracked + 1] = { path = path, xy = xy, old_path = old_path, x = x, y = y }
    else
      if x ~= ' ' and x ~= '?' then
        staged[#staged + 1] = { path = path, xy = xy, old_path = old_path, x = x, y = y }
      end
      if y ~= ' ' and y ~= '?' then
        unstaged[#unstaged + 1] = { path = path, xy = xy, old_path = old_path, x = x, y = y }
      end
    end

    if not seen[path] then
      seen[path] = true
      changes[#changes + 1] = { path = path, xy = xy, old_path = old_path, x = x, y = y }
    end

    i = i + 1
    ::continue::
  end
  return { staged = staged, unstaged = unstaged, untracked = untracked, changes = changes }
end

--- Build a hierarchical tree of nodes (directories + files) for the
--- given list of file entries within a section. By default, directories
--- without an explicit entry in expanded_dirs are open.
function M.files_to_tree_nodes(files, expanded_dirs, section_key, root, expand_dirs)
  expanded_dirs = expanded_dirs or {}
  local cwd = root or M.git_root()
  if not cwd then return {} end
  local root_dirs, root_files = {}, {}

  local function get_or_create_dir(dirs_table, name, abs_prefix)
    for _, d in ipairs(dirs_table) do
      if d.name == name then return d end
    end
    local dir = {
      name = name,
      type = 'directory',
      abs_path = abs_prefix .. '/' .. name,
      expanded = expand_dirs ~= false,
      children = nil,
      _subdirs = {},
      _files = {},
    }
    dirs_table[#dirs_table + 1] = dir
    return dir
  end

  for _, file in ipairs(files) do
    local parts = vim.split(file.path, '/', { trimempty = true })
    local node_base = {
      type = 'file',
      abs_path = cwd .. '/' .. file.path,
      rel_path = file.path,
      xy = file.xy, x = file.x, y = file.y,
      old_path = file.old_path,
      section = section_key,
      stash_ref = file.stash_ref,
    }
    if #parts == 1 then
      node_base.name = parts[1]
      root_files[#root_files + 1] = node_base
    else
      local current_dirs = root_dirs
      local abs_prefix = cwd
      local target_dir
      for di = 1, #parts - 1 do
        target_dir = get_or_create_dir(current_dirs, parts[di], abs_prefix)
        abs_prefix = abs_prefix .. '/' .. parts[di]
        target_dir.abs_path = abs_prefix
        current_dirs = target_dir._subdirs
      end
      node_base.name = parts[#parts]
      target_dir._files[#target_dir._files + 1] = node_base
    end
  end

  local function file_is_deleted(f)
    if f.section == 'staged' or f.section == 'stash' then return f.x == 'D' end
    if f.section == 'unstaged' then return f.y == 'D' end
    if f.section == 'changes' then return f.x == 'D' or f.y == 'D' end
    return false
  end

  -- A directory is all_deleted when every descendant file is a deletion
  -- in this section (children are finalized before parents, so subdirs
  -- already carry their own all_deleted flag). The section tree only
  -- contains changed files, so "all changes are deletions" alone can't
  -- tell a truly removed directory from one that still has untouched
  -- files; require the directory to be gone from disk as well.
  local function dir_all_deleted(dir)
    local children = dir.children
    if not children or #children == 0 then return false end
    for _, c in ipairs(children) do
      if c.type == 'directory' then
        if not c.all_deleted then return false end
      elseif not file_is_deleted(c) then
        return false
      end
    end
    return vim.uv.fs_stat(dir.abs_path) == nil
  end

  local function finalize(dirs_table, files_table)
    local nodes = {}
    table.sort(dirs_table, function(a, b) return a.name < b.name end)
    table.sort(files_table, function(a, b) return a.name < b.name end)
    for _, dir in ipairs(dirs_table) do
      dir.children = finalize(dir._subdirs, dir._files)
      dir._subdirs, dir._files = nil, nil
      dir.all_deleted = dir_all_deleted(dir)
      -- Merge each column independently, including spaces. Keep the summary
      -- separate from xy: a directory is not a porcelain file entry.
      local x, y, conflict
      for _, child in ipairs(dir.children) do
        local summary = child.git_summary
        local xy = summary and summary.xy or child.xy
        if xy then
          local cx, cy = xy:sub(1, 1), xy:sub(2, 2)
          x = x == nil and cx or (x == cx and x or '*')
          y = y == nil and cy or (y == cy and y or '*')
          conflict = conflict or (summary and summary.conflict)
            or cx == 'U' or cy == 'U' or (cx == cy and (cx == 'A' or cx == 'D'))
        end
      end
      if x then
        dir.git_summary = { xy = x .. y, conflict = not not conflict, section = section_key }
      end
      if expanded_dirs[dir.abs_path] ~= nil then
        dir.expanded = expanded_dirs[dir.abs_path]
      end
      nodes[#nodes + 1] = dir
    end
    for _, f in ipairs(files_table) do nodes[#nodes + 1] = f end
    return nodes
  end

  return finalize(root_dirs, root_files)
end

function M.update_sections_from_stdout(tab_state, stdout)
  tab_state.sections = M.parse(stdout)
end

function M.parse_stash_list(stdout)
  local stashes = {}
  if not stdout or stdout == '' then return stashes end
  for line in stdout:gmatch('[^\n]+') do
    local ref, msg = line:match('^(.-)%z(.*)$')
    if ref then
      stashes[#stashes + 1] = { ref = ref, message = msg }
    end
  end
  return stashes
end

function M.parse_stash_files(stdout)
  local files = {}
  if not stdout or stdout == '' then return files end
  for line in stdout:gmatch('[^\n]+') do
    local status, path = line:match('^(%S+)%s+(.+)$')
    if status and path then
      files[#files + 1] = { name = vim.fs.basename(path), path = path, status = status }
    end
  end
  return files
end

return M
