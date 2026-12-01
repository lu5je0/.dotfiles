local state = require('lu5je0.ext.sidebar.state')
local git_ops = require('lu5je0.ext.git.common.git-ops')
local index = require('lu5je0.ext.git.common.index-snapshot')
local worktree = require('lu5je0.ext.git.common.worktree-snapshot')

local M = {}

local log_batch = git_ops.log_batch

local function git_root()
  return require('lu5je0.ext.sidebar.sources.git_changes.parser').git_root()
end

local function history(root)
  local histories = state.git_changes.histories
  histories[root] = histories[root] or { undo = {}, redo = {} }
  return histories[root]
end

local function push_undo(root, label, ops)
  local stacks = history(root)
  table.insert(stacks.undo, { label = label, ops = ops })
  stacks.redo = {}
end

local function git_changes_mod()
  return require('lu5je0.ext.sidebar.sources.git_changes')
end

local function refresh()
  git_changes_mod().refresh()
end

local function reload_buf(abs_path)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.api.nvim_buf_get_name(buf) == abs_path then
      vim.api.nvim_buf_call(buf, function() vim.cmd('checktime') end)
      break
    end
  end
end

-- ── helpers ─────────────────────────────────────────────

local function find_section_for_line(line)
  return git_changes_mod().find_section_for_line(line)
end

local function effective_section_for_file(section_key, node)
  if section_key ~= 'changes' then
    return section_key
  end
  local x = (node.x or (node.xy or ''):sub(1, 1))
  local y = (node.y or (node.xy or ''):sub(2, 2))
  if x == '?' then
    return 'untracked'
  elseif y ~= ' ' then
    return 'unstaged'
  else
    return 'staged'
  end
end

local function get_file_item()
  if not state:is_open() then return nil, nil end
  local line = vim.api.nvim_win_get_cursor(state.win)[1]
  local item = state.git_changes.display_items[line]
  if not item or item._is_section or not item.node or item.type ~= 'file' then
    return nil, nil
  end
  return item, find_section_for_line(line)
end

local function collect_files_under(node)
  local files = {}
  local function walk(n)
    if not n then return end
    if n.type == 'file' then
      files[#files + 1] = n
    elseif n.children then
      for _, child in ipairs(n.children) do walk(child) end
    end
  end
  walk(node)
  return files
end

local function get_section_key()
  if not state:is_open() then return nil end
  local line = vim.api.nvim_win_get_cursor(state.win)[1]
  local item = state.git_changes.display_items[line]
  if item and item._is_section then
    return item.section
  end
  return find_section_for_line(line)
end

local function stage_paths(paths, section)
  local root = git_root()
  local ok, op = pcall(index.change, root, paths, { 'add', '--' })
  if not ok then
    vim.notify(tostring(op), vim.log.levels.ERROR)
    return false
  end
  push_undo(root, 'staged', { op })
  log_batch('staged', section, #paths, function(write)
    for _, path in ipairs(paths) do write('Staged ' .. root .. '/' .. path) end
  end)
  return true
end

-- ── stage file (a) ──────────────────────────────────────

function M.stage_file()
  local item, section_key = get_file_item()
  if not item then return end
  local node = item.node
  local eff = effective_section_for_file(section_key, node)

  if eff == 'staged' then
    vim.notify('Already staged', vim.log.levels.INFO)
    return
  end

  local path = node.rel_path or node.name
  if not stage_paths({ path }, eff) then return end
  vim.notify('Staged ' .. path, vim.log.levels.INFO)
  refresh()
end

-- ── stage section (A) ───────────────────────────────────

function M.stage_section()
  local section_key = get_section_key()
  if not section_key then return end

  local sections = state.git_changes.sections
  local files = sections[section_key] or {}
  local paths = {}
  for _, file in ipairs(files) do
    local x, y = (file.xy or ''):sub(1, 1), (file.xy or ''):sub(2, 2)
    if x == '?' or (y ~= ' ' and y ~= '?') then
      paths[#paths + 1] = file.path
    end
  end

  if #paths == 0 then
    vim.notify('Already staged', vim.log.levels.INFO)
    return
  end

  if not stage_paths(paths, section_key) then return end
  vim.notify(string.format('Staged %d files', #paths), vim.log.levels.INFO)
  refresh()
end

-- ── discard (x / X) ────────────────────────────────────

local function discard(files, section, label)
  local root = git_root()
  local tracked, untracked, staged = {}, {}, {}
  local groups = { unstaged = tracked, untracked = untracked, staged = staged }
  for _, file in ipairs(files) do
    local group = groups[effective_section_for_file(section, file)]
    if not group then return end
    local path = file.rel_path or file.path or file.name
    table.insert(group, path)
  end

  local ok, ops = pcall(worktree.plan_discard, root, tracked, untracked, staged)
  if not ok then
    vim.notify(tostring(ops), vim.log.levels.ERROR)
    return
  end
  if #staged > 0 then table.insert(ops, 1, { type = 'unstage', paths = staged }) end
  if #ops == 0 then return end
  local stacks = history(root)
  local undo_count = #stacks.undo
  local pending = { { label = label, ops = ops } }
  local done = git_ops.transfer(root, pending, stacks.undo, 'before', 'after')
  if #stacks.undo > undo_count then
    stacks.redo = {}
    local applied = stacks.undo[#stacks.undo].ops
    log_batch(label, section, #files, function(write)
      local count = 0
      for _, op in ipairs(applied) do
        if op.type == 'file' then
          local source = op.before
          local path = root .. '/' .. op.path
          if source and source.blob then
            write(('Discarded %s. Original mode %o. Restore: git cat-file blob %s > %s')
              :format(path, source.mode, source.blob, vim.fn.shellescape(path)))
          elseif source then
            write(('Discarded symlink %s -> %s'):format(path, source.link))
          else
            write('Restored missing file ' .. path)
          end
          count = count + 1
          reload_buf(root .. '/' .. op.path)
        elseif op.type == 'index' then
          for _, path in ipairs(op.paths) do write('Unstaged ' .. root .. '/' .. path) end
          count = count + #op.paths
        end
      end
      return count
    end)
  end
  if done then
    local action = #staged == #files and 'Unstaged ' or 'Discarded '
    local subject = #files == 1 and (files[1].rel_path or files[1].path or files[1].name) or (#files .. ' files')
    vim.notify(action .. subject, vim.log.levels.INFO)
  end
  refresh()
end

function M.unstage_file()
  local item, section = get_file_item()
  if not item then return end
  if effective_section_for_file(section, item.node) ~= 'staged' then
    vim.notify('Not staged', vim.log.levels.INFO)
    return
  end
  discard({ item.node }, 'staged', 'unstaged')
end

function M.discard_file()
  if not state:is_open() then return end
  local line = vim.api.nvim_win_get_cursor(state.win)[1]
  local item = state.git_changes.display_items[line]
  if not item or item._is_section or not item.node then return end
  local section = find_section_for_line(line)
  if item.type == 'file' then
    discard({ item.node }, section, 'discarded')
  elseif item.type == 'dir' then
    local files = collect_files_under(item.node)
    if #files == 0 then return end
    if vim.fn.confirm('Discard ' .. #files .. ' files in ' .. item.node.name .. '/?', '&Yes\n&No', 2) == 1 then
      discard(files, section, 'discarded dir')
    end
  end
end

function M.discard_section()
  local section = get_section_key()
  local files = state.git_changes.sections[section] or {}
  if #files == 0 then return end
  local label = section:sub(1, 1):upper() .. section:sub(2)
  if vim.fn.confirm('Discard all ' .. label .. ' (' .. #files .. ' files)?', '&Yes\n&No', 2) == 1 then
    discard(files, section, 'discarded')
  end
end

-- ── drop stash (x on stash entry) ──────────────────────

function M.drop_stash()
  if not state:is_open() then return end
  local line = vim.api.nvim_win_get_cursor(state.win)[1]
  local item = state.git_changes.display_items[line]
  if not item or not item.node or not item.node._is_stash then return end

  local stash_ref = item.node.stash_ref
  local sha_result = vim.system({ 'git', 'rev-parse', stash_ref }, { text = true }):wait()
  local sha = (sha_result.stdout or ''):gsub('%s+$', '')
  if sha_result.code ~= 0 or sha == '' then
    vim.notify('Failed to resolve ' .. stash_ref, vim.log.levels.ERROR)
    return
  end

  local drop_result = vim.system({ 'git', 'stash', 'drop', stash_ref }, { text = true }):wait()
  if drop_result.code ~= 0 then
    vim.notify('Failed to drop ' .. stash_ref .. ': ' .. (drop_result.stderr or ''), vim.log.levels.ERROR)
    return
  end

  local stash_msg = item.node.stash_message or ''
  push_undo(git_root(), 'dropped', { { type = 'stash', sha = sha, message = stash_msg } })
  log_batch('dropped', 'stash', 1, function(write)
    write(string.format('Dropped %s. Restore: git stash store -m %s %s',
      stash_ref, vim.fn.shellescape(stash_msg), sha))
  end)
  vim.notify('Dropped ' .. stash_ref, vim.log.levels.INFO)

  local entries = state.git_changes._stash_entries or {}
  for i, s in ipairs(entries) do
    if s.ref == stash_ref then table.remove(entries, i); break end
  end
  git_changes_mod().render()
  pcall(vim.api.nvim_win_set_cursor, state.win, { math.min(line, vim.api.nvim_buf_line_count(state.buf)), 0 })
  git_changes_mod().reload_stash_list()
end

-- ── undo / redo ─────────────────────────────────────────

local function post_undo_redo_refresh()
  refresh()
  git_changes_mod().reload_stash_list(function()
    for i, item in ipairs(state.git_changes.display_items or {}) do
      if item.node and item.node._is_stash and item.node.stash_ref == 'stash@{0}' then
        pcall(vim.api.nvim_win_set_cursor, state.win, { i, 0 })
        return
      end
    end
  end)
end

local function replay(stack_name, other, from, to, message)
  local root = git_root()
  local stacks = history(root)
  local stack = stacks[stack_name]
  local entry = stack[#stack]
  if not entry then
    vim.notify('Nothing to ' .. stack_name, vim.log.levels.INFO)
    return
  end
  local ops = vim.list_slice(entry.ops)
  if git_ops.transfer(root, stack, stacks[other], from, to) then
    vim.notify(message .. entry.label, vim.log.levels.INFO)
  end
  for _, op in ipairs(ops) do
    if op.type == 'file' then reload_buf(root .. '/' .. op.path) end
  end
  post_undo_redo_refresh()
end

function M.undo_last_action()
  replay('undo', 'redo', 'after', 'before', 'Undid ')
end

function M.redo_last_action()
  replay('redo', 'undo', 'before', 'after', 'Redid ')
end

return M
