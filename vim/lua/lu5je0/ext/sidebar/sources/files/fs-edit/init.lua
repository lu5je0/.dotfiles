local buffer = require('lu5je0.ext.sidebar.sources.files.fs-edit.buffer')
local cursor = require('lu5je0.ext.sidebar.sources.files.fs-edit.cursor')
local fmt = require('lu5je0.ext.sidebar.sources.files.fs-edit.format')
local hunks = require('lu5je0.ext.sidebar.sources.files.fs-edit.hunks')
local model = require('lu5je0.ext.sidebar.sources.files.fs-edit.model')
local operator = require('lu5je0.ext.sidebar.sources.files.fs-edit.operator')
local storage = require('lu5je0.ext.sidebar.sources.files.fs-edit.storage')
local tree = require('lu5je0.ext.sidebar.sources.files.fs-edit.tree')

local M = {}

local sessions = {}

local function find_sidebar_node(root, abs_path)
  if root.abs_path == abs_path then
    return root
  end
  if not root.children then
    return nil
  end
  for _, child in ipairs(root.children) do
    if child.abs_path == abs_path then
      return child
    end
    if child.type == 'directory' and vim.startswith(abs_path, child.abs_path .. '/') then
      local found = find_sidebar_node(child, abs_path)
      if found then
        return found
      end
    end
  end
end

local function collect_expanded_paths(node, out)
  if not node or not node.children then
    return
  end
  for _, child in ipairs(node.children) do
    if child.type == 'directory' and child.expanded then
      out[child.abs_path] = true
      collect_expanded_paths(child, out)
    end
  end
end

local function new_session(root_dir)
  local state = require('lu5je0.ext.sidebar.state')
  local session = model.new(root_dir)

  local seed = {}
  if state.files and state.files.root then
    local sidebar_node = find_sidebar_node(state.files.root, root_dir)
    if sidebar_node then
      collect_expanded_paths(sidebar_node, seed)
    end
  end
  model.rebuild(session, seed)
  buffer.create(session)
  return session
end

function M.open(node, opts)
  opts = opts or {}
  local root_dir = node.type == 'directory' and node.abs_path or vim.fs.dirname(node.abs_path)
  for buf, session in pairs(sessions) do
    if session.root_dir == root_dir and vim.api.nvim_buf_is_valid(buf) then
      if buffer.show(session, opts, false) then
        buffer.refresh(session)
      end
      return
    end
  end

  local session = new_session(root_dir)
  local buf = session.buf
  if not buffer.show(session, opts, true) then
    vim.api.nvim_buf_delete(buf, { force = true })
    return
  end
  sessions[buf] = session
  buffer.attach(session)
  cursor.attach(buf)
  operator.attach(buf)

  vim.api.nvim_create_autocmd({ 'BufWipeout', 'BufDelete' }, {
    buffer = buf,
    callback = function()
      sessions[buf] = nil
    end,
  })
  vim.api.nvim_create_autocmd('BufWriteCmd', {
    buffer = buf,
    callback = function()
      storage.save(session)
    end,
  })
  vim.api.nvim_create_autocmd('BufReadCmd', {
    buffer = buf,
    callback = function()
      storage.reload(session)
    end,
  })

  local function map(key, action, arg)
    vim.keymap.set('n', key, function()
      action(session, arg)
    end, { buffer = buf, nowait = true })
  end
  map('<CR>', tree.enter)
  map('K', tree.info)
  map('p', tree.paste, 'p')
  map('P', tree.paste, 'P')
  map('o', tree.insert, 'o')
  map('O', tree.insert, 'O')
  map('<leader>gg', hunks.preview)
  map('<leader>gu', hunks.reset)
  map('q', buffer.close)
  map('<leader>q', buffer.close, true)
end

function M.open_dir(dir_path, opts)
  opts = opts or {}
  dir_path = vim.fn.fnamemodify(dir_path, ':p'):gsub('/$', '')
  local replace = opts.replace
  if replace == nil then
    replace = true
  end
  M.open({ type = 'directory', abs_path = dir_path }, { replace = replace, inplace = opts.inplace })
end

M._parse_line = fmt.parse_line
M._sessions = sessions

return M
