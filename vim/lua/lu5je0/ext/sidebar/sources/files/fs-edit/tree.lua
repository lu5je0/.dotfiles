local buffer = require('lu5je0.ext.sidebar.sources.files.fs-edit.buffer')
local model = require('lu5je0.ext.sidebar.sources.files.fs-edit.model')
local fmt = require('lu5je0.ext.sidebar.sources.files.fs-edit.format')
local window = require('lu5je0.ext.sidebar.window')

local M = {}

local function id_order_insert_after(session, after_id, ids)
  local pos
  for k, oid in ipairs(session.id_order) do
    if oid == after_id then
      pos = k
      break
    end
  end
  if pos then
    for k = #ids, 1, -1 do
      table.insert(session.id_order, pos + 1, ids[k])
    end
  else
    vim.list_extend(session.id_order, ids)
  end
end

local function prune_id_order(session, removed_ids)
  if not next(removed_ids) then
    return
  end
  local surviving = {}
  for _, l in ipairs(buffer.lines(session)) do
    local lid = fmt.parse_line(l, session.folds)
    if lid then
      surviving[lid] = true
    end
  end
  local new_order = {}
  for _, oid in ipairs(session.id_order) do
    if not removed_ids[oid] or surviving[oid] then
      new_order[#new_order + 1] = oid
    end
  end
  session.id_order = new_order
end

function M.replace_subtree(session, line_nr, depth, header)
  local rest = vim.api.nvim_buf_get_lines(session.buf, line_nr, -1, false)
  local removed = 0
  local removed_ids = {}
  for _, l in ipairs(rest) do
    if l ~= '' and l:match('%S') then
      local lid, _, d = fmt.parse_line(l, session.folds)
      if d <= depth then
        break
      end
      if lid then
        removed_ids[lid] = true
      end
    end
    removed = removed + 1
  end
  vim.api.nvim_buf_set_lines(session.buf, line_nr - 1, line_nr + removed, false, { header })
  prune_id_order(session, removed_ids)
end

function M.enter(session)
  local was_modified = vim.bo[session.buf].modified
  local line_nr = vim.api.nvim_win_get_cursor(0)[1]
  local rec = buffer.reconcile(session)
  local elem = rec.by_line[line_nr]
  if not elem then
    return
  end
  local line = vim.api.nvim_buf_get_lines(session.buf, line_nr - 1, line_nr, false)[1]
  local _, _, depth = fmt.parse_line(line or '')

  -- yy+p duplicate of a dir line: mint a persistent copy node so this line
  -- gets its own identity/expansion state, then fall through to expand it.
  if elem.kind == 'copy' and not elem.id and elem.type == 'directory' then
    local src = session.nodes[elem.src_id]
    if not src then
      return
    end
    local node = model.mint_copy(session, src, elem.name)
    local indent = line:match('^(%s*)') or ''
    vim.api.nvim_buf_set_lines(session.buf, line_nr - 1, line_nr, false, { fmt.format_line(indent, node.id, node.name .. '/', false) })
    id_order_insert_after(session, elem.src_id, { node.id })
    rec = buffer.reconcile(session)
    elem = rec.by_line[line_nr]
    if not elem then
      return
    end
  end

  if elem.type == 'directory' and elem.id and (elem.kind == 'entity' or elem.kind == 'copy') then
    local indent = line:match('^(%s*)') or ''
    if elem.expanded then
      local fold_id = model.collapse(session, elem)
      local header = fmt.format_line(indent, fold_id, elem.name .. '/', false)
      M.replace_subtree(session, line_nr, depth, header)
    else
      local child_lines, new_ids = model.expand(session, elem, depth + 1)
      table.insert(child_lines, 1, fmt.format_line(indent, elem.id, elem.name .. '/', true))
      vim.api.nvim_buf_set_lines(session.buf, line_nr - 1, line_nr, false, child_lines)
      id_order_insert_after(session, elem.id, new_ids)
    end
    local pending = buffer.refresh(session)
    vim.bo[session.buf].modified = was_modified or pending
  elseif elem.type ~= 'directory' then
    if elem.kind == 'entity' and session.disk[elem.id] then
      window.open_file(session.disk[elem.id].path)
    elseif elem.kind == 'copy' then
      local dk = elem.origin and session.disk[elem.origin]
      if dk then
        window.open_file(dk.path)
      end
    end
  end
end

local function is_expanded_at(session, row)
  local rec = buffer.reconcile(session)
  local elem = rec.by_line[row]
  return elem ~= nil and elem.type == 'directory' and elem.expanded == true
end

function M.paste(session, put_cmd)
  local buf = session.buf
  local cur_line = vim.api.nvim_get_current_line()
  local _, _, cur_depth, cur_is_dir = fmt.parse_line(cur_line)
  local cur_row = vim.api.nvim_win_get_cursor(0)[1]
  local target_depth = (put_cmd == 'p' and cur_is_dir and is_expanded_at(session, cur_row)) and (cur_depth + 1) or cur_depth

  local before = vim.api.nvim_buf_line_count(buf)
  vim.cmd('normal! ' .. put_cmd)
  local after = vim.api.nvim_buf_line_count(buf)
  local pasted_count = after - before
  if pasted_count <= 0 then
    return
  end

  local paste_start = vim.api.nvim_win_get_cursor(0)[1]
  local paste_end = paste_start + pasted_count - 1

  local pasted = vim.api.nvim_buf_get_lines(buf, paste_start - 1, paste_end, false)
  local min_indent
  for _, l in ipairs(pasted) do
    if l:match('%S') then
      local indent = #(l:match('^(%s*)') or '')
      if not min_indent or indent < min_indent then
        min_indent = indent
      end
    end
  end
  min_indent = min_indent or 0

  local target_prefix = string.rep('  ', target_depth)
  local rewritten = {}
  for i, l in ipairs(pasted) do
    if l:match('%S') then
      local indent = l:match('^(%s*)') or ''
      local extra = math.max(0, #indent - min_indent)
      rewritten[i] = target_prefix .. string.rep(' ', extra) .. l:sub(#indent + 1)
    else
      rewritten[i] = l
    end
  end
  vim.api.nvim_buf_set_lines(buf, paste_start - 1, paste_end, false, rewritten)
end

function M.insert(session, direction)
  local buf = session.buf
  local cur_line = vim.api.nvim_get_current_line()
  local _, _, cur_depth, cur_is_dir = fmt.parse_line(cur_line)
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local target_depth = (direction == 'o' and cur_is_dir and is_expanded_at(session, row)) and (cur_depth + 1) or cur_depth
  local indent = string.rep('  ', target_depth)
  local placeholder = fmt.PLACEHOLDER

  local insert_row = direction == 'o' and row or (row - 1)
  vim.api.nvim_buf_set_lines(buf, insert_row, insert_row, false, { indent .. placeholder })
  vim.api.nvim_win_set_cursor(0, { insert_row + 1, #indent + #placeholder })
  vim.cmd('startinsert!')
end

function M.info(session)
  local buf = session.buf
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local rec = buffer.reconcile(session)
  model.diff(session) -- annotate wpath
  local elem = rec.by_line[row]
  if elem and elem.wpath then
    require('lu5je0.ext.sidebar.sources.files.info').show_for_path(elem.wpath, { win = 0, buf = buf, line = row })
  end
end

return M
