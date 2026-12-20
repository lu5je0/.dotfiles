local actions = require('lu5je0.ext.sidebar.sources.files.fs-edit.actions')
local buffer = require('lu5je0.ext.sidebar.sources.files.fs-edit.buffer')
local confirm = require('lu5je0.ext.sidebar.sources.files.fs-edit.confirm')
local model = require('lu5je0.ext.sidebar.sources.files.fs-edit.model')
local safety = require('lu5je0.ext.sidebar.sources.files.fs-edit.safety')
local pu = require('lu5je0.ext.sidebar.sources.files.fs-edit.path_util')

local M = {}

-- A rebuilt disk snapshot assigns new identities. Old buffer undo records
-- must never be interpreted against those identities.
local function replace_snapshot_lines(session, lines)
  local undo_levels = vim.bo[session.buf].undolevels
  vim.bo[session.buf].undolevels = -1
  local ok, err = pcall(vim.api.nvim_buf_set_lines, session.buf, 0, -1, false, lines)
  vim.bo[session.buf].undolevels = undo_levels
  if not ok then
    error(err)
  end
end

local function rebuild(session, expanded, ids)
  model.rebuild(session, expanded, ids)
  replace_snapshot_lines(session, model.render_all(session))
  buffer.refresh(session)
  vim.bo[session.buf].modified = false
end

function M.reload(session)
  local buf = session.buf
  if vim.bo[buf].modified then
    local choice = vim.fn.confirm('Discard unsaved changes and refresh?', '&Yes\n&No', 2)
    if choice ~= 1 then
      return
    end
  end
  -- keep expanded dirs by their disk paths (pending renames discarded)
  local expanded = {}
  for id, n in pairs(session.nodes) do
    if n.kind == 'entity' and n.type == 'directory' and n.expanded and session.disk[id] then
      expanded[session.disk[id].path] = true
    end
  end
  rebuild(session, expanded)
  buffer.conceal_ids()
end

local function post_save_reset(session, acts)
  local expanded, ids = model.expanded_paths(session)
  local function expand_ancestors(p)
    pu.iter_ancestors(p, session.root_dir, function(parent)
      expanded[parent] = true
    end)
  end
  for _, a in ipairs(acts) do
    if a.name == 'create' then
      local dst = a.dst
      if vim.endswith(dst, '/') then
        local d = pu.strip_slash(dst)
        expanded[d] = true
        expand_ancestors(d)
      else
        expand_ancestors(dst)
      end
    elseif a.name == 'move' or a.name == 'copy' then
      if a.dst then
        expand_ancestors(pu.strip_slash(a.dst))
      end
    end
  end
  rebuild(session, expanded, ids)
end

function M.save(session)
  if not vim.bo[session.buf].modified then
    return
  end

  buffer.reconcile(session)
  local dupes = model.check_dupes(session)
  local acts = model.diff(session)

  if #acts == 0 and #dupes == 0 then
    vim.bo[session.buf].modified = false
    return
  end

  actions.add_implicit_creates(acts, session.root_dir)

  confirm.show(acts, dupes, session.root_dir, function(confirmed)
    if not confirmed then
      return
    end
    local function verify(ordered)
      return safety.verify(session, ordered)
    end
    if not actions.execute_actions(acts, verify) then
      return
    end
    post_save_reset(session, acts)

    local sidebar_state = require('lu5je0.ext.sidebar.state')
    if sidebar_state:is_open() then
      local ok, files = pcall(require, 'lu5je0.ext.sidebar.sources.files')
      if ok then
        files.refresh()
      end
    end
  end)
end

return M
