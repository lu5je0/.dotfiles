local buffer = require('lu5je0.ext.sidebar.sources.files.fs-edit.buffer')
local tree = require('lu5je0.ext.sidebar.sources.files.fs-edit.tree')
local model = require('lu5je0.ext.sidebar.sources.files.fs-edit.model')
local fmt = require('lu5je0.ext.sidebar.sources.files.fs-edit.format')
local pu = require('lu5je0.ext.sidebar.sources.files.fs-edit.path_util')

local M = {}

function M.preview(session)
  local buf = session.buf
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local rec = buffer.reconcile(session)
  local acts, reachable = model.diff(session)
  local elem = rec.by_line[row]
  local scope = elem and elem.wpath
  local is_dir = elem and elem.type == 'directory'

  local content = {}
  local function add(prefix, p)
    content[#content + 1] = prefix .. ' ' .. pu.rel(session.root_dir, p)
  end

  for _, a in ipairs(acts) do
    local s = a.src and pu.strip_slash(a.src)
    local d = a.dst and pu.strip_slash(a.dst)
    local hits
    if not scope then
      hits = false
    elseif is_dir then
      hits = (s and pu.inside(s, scope)) or (d and pu.inside(d, scope))
    else
      hits = (s == pu.strip_slash(scope)) or (d == pu.strip_slash(scope))
    end
    if hits then
      if a.name == 'create' then
        add('+', a.dst)
      elseif a.name == 'delete' then
        add('-', a.src)
      elseif a.name == 'move' then
        add('-', a.src)
        add('+', a.dst)
      elseif a.name == 'copy' then
        add('*', a.src)
        add('+', a.dst)
      end
    end
  end

  for _, del in ipairs(model.deleted_entries(session, rec, reachable)) do
    if del.row == row then
      add('-', del.path)
    end
  end

  if #content == 0 then
    vim.notify('No change at cursor', vim.log.levels.INFO)
    return
  end

  local pbuf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(pbuf, 0, -1, false, content)
  vim.bo[pbuf].filetype = 'diff'
  vim.bo[pbuf].modifiable = false
  local w = 0
  for _, l in ipairs(content) do
    w = math.max(w, vim.fn.strdisplaywidth(l))
  end
  w = math.min(math.max(w + 2, 20), vim.o.columns - 4)
  local h = math.min(#content, math.max(1, vim.o.lines - 6))
  vim.api.nvim_open_win(pbuf, false, {
    relative = 'cursor',
    row = 1,
    col = 0,
    width = w,
    height = h,
    style = 'minimal',
    border = 'rounded',
    focusable = false,
  })
  vim.api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI', 'InsertEnter', 'BufLeave' }, {
    buffer = buf,
    once = true,
    callback = function()
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == pbuf then
          vim.api.nvim_win_close(win, true)
        end
      end
      if vim.api.nvim_buf_is_valid(pbuf) then
        vim.api.nvim_buf_delete(pbuf, { force = true })
      end
    end,
  })
end

local function reset_directory(session, rec, all_lines, cursor_row)
  local buf = session.buf
  local cursor_elem = rec.by_line[cursor_row]

  -- collapsed entity dir with a stash: reset the stash to disk state
  -- (rescan re-claims tracked ids; clearing would read as deletions)
  if cursor_elem and cursor_elem.kind == 'entity' and cursor_elem.type == 'directory' and not cursor_elem.expanded and cursor_elem.loaded then
    model.reset_children(session, cursor_elem)
    local indent = all_lines[cursor_row]:match('^%s*')
    local header = fmt.format_line(indent, cursor_elem.id, cursor_elem.name .. '/', false)
    vim.api.nvim_buf_set_lines(buf, cursor_row - 1, cursor_row, false, { header })
    buffer.refresh(session)
    return cursor_row
  end

  -- Resetting an expanded copy also removes its visible children.
  local function copy_dir_at(row)
    local e = rec.by_line[row]
    return (e and e.kind == 'copy' and e.id and e.type == 'directory' and e.expanded) and e or nil
  end
  local target_row
  if copy_dir_at(cursor_row) then
    target_row = cursor_row
  else
    local _, _, cursor_depth = fmt.parse_line(all_lines[cursor_row] or '')
    for j = cursor_row - 1, 1, -1 do
      local l = all_lines[j]
      if l and l:match('%S') then
        local _, _, pd = fmt.parse_line(l)
        if pd < cursor_depth then
          if copy_dir_at(j) then
            target_row = j
          end
          if pd == 0 then
            break
          end
          cursor_depth = pd
        end
      end
    end
  end
  if target_row then
    local cnode = rec.by_line[target_row]
    local _, _, pd = fmt.parse_line(all_lines[target_row])
    cnode.loaded = false
    cnode.children = {}
    cnode.expanded = false
    cnode.fold_id, cnode.folded_children, cnode.initial_items = nil, nil, nil
    local indent = all_lines[target_row]:match('^(%s*)') or ''
    local header = fmt.format_line(indent, cnode.id, cnode.name .. '/', false)
    tree.replace_subtree(session, target_row, pd, header)
    buffer.refresh(session)
    return target_row
  end
end

local function changed_rows(session, rec, all_lines, dupes)
  -- changed line set: renamed/displaced entities, creates, copies, dupes
  local changed_set = {}
  for lnum, elem in pairs(rec.by_line) do
    if elem.kind == 'entity' then
      local dk = session.disk[elem.id]
      if dk and elem.wpath and elem.wpath ~= dk.path then
        changed_set[lnum] = true
      end
    elseif elem.kind ~= 'ghost' then
      changed_set[lnum] = true
    end
  end
  if #dupes > 0 then
    local id_counts = {}
    for _, l in ipairs(all_lines) do
      local lid = fmt.parse_line(l, session.folds)
      if lid then
        id_counts[lid] = (id_counts[lid] or 0) + 1
      end
    end
    for i, l in ipairs(all_lines) do
      local lid = fmt.parse_line(l, session.folds)
      if lid and id_counts[lid] > 1 then
        changed_set[i] = true
      end
    end
  end

  return changed_set
end

local function original_line(session, id)
  local dk = session.disk[id]
  if not dk then
    return nil
  end
  local rel = dk.path:sub(#session.root_dir + 2)
  local orig_depth = 0
  for _ in rel:gmatch('/') do
    orig_depth = orig_depth + 1
  end
  local indent = string.rep('  ', orig_depth)
  local restored = dk.type == 'directory' and (dk.name .. '/') or dk.name
  local expanded
  if dk.type == 'directory' then
    expanded = session.nodes[id].expanded == true
  end
  return fmt.format_line(indent, id, restored, expanded)
end

-- Return the first row covered so another cursor in the same hunk skips it.
local function reset_hunk_at(session, cursor_row)
  local buf = session.buf
  local all_lines = buffer.lines(session)
  local rec = model.reconcile(session, all_lines)
  local acts, reachable = model.diff(session)
  local dir_row = reset_directory(session, rec, all_lines, cursor_row)
  if dir_row then
    return dir_row
  end

  local dupes = model.check_dupes(session)
  if #acts == 0 and #dupes == 0 then
    return
  end

  local changed_set = changed_rows(session, rec, all_lines, dupes)
  local deleted_to_restore = {}
  for _, del in ipairs(model.deleted_entries(session, rec, reachable)) do
    if del.row == cursor_row then
      deleted_to_restore[#deleted_to_restore + 1] = del
    end
  end

  if not changed_set[cursor_row] and #deleted_to_restore == 0 then
    return
  end

  local hunk_start = cursor_row
  if changed_set[cursor_row] then
    while hunk_start > 1 and changed_set[hunk_start - 1] do
      hunk_start = hunk_start - 1
    end
    local hunk_end = cursor_row
    while hunk_end < #all_lines and changed_set[hunk_end + 1] do
      hunk_end = hunk_end + 1
    end

    local ids_before_hunk = {}
    for i = 1, hunk_start - 1 do
      local lid = fmt.parse_line(all_lines[i], session.folds)
      if lid then
        ids_before_hunk[lid] = true
      end
    end

    for i = hunk_end, hunk_start, -1 do
      local id = fmt.parse_line(all_lines[i], session.folds)
      if not id or ids_before_hunk[id] then
        vim.api.nvim_buf_set_lines(buf, i - 1, i, false, {})
      else
        local restored = session.disk[id] and session.disk[id].tracked and original_line(session, id)
        if restored then
          vim.api.nvim_buf_set_lines(buf, i - 1, i, false, { restored })
        else
          vim.api.nvim_buf_set_lines(buf, i - 1, i, false, {})
        end
        ids_before_hunk[id] = true
      end
    end
  end

  for _, del in ipairs(deleted_to_restore) do
    local restored = original_line(session, del.id)
    if restored then
      vim.api.nvim_buf_set_lines(buf, cursor_row, cursor_row, false, { restored })
    end
  end
  return hunk_start
end

function M.reset(session)
  require('lu5je0.ext.multicursor.guard').preserve(function(done, rows)
    rows = rows or { vim.api.nvim_win_get_cursor(0)[1] }
    table.sort(rows, function(a, b)
      return a > b
    end)
    local first_reset
    for _, row in ipairs(rows) do
      if not first_reset or row < first_reset then
        first_reset = reset_hunk_at(session, row) or first_reset
      end
    end
    if not first_reset then
      vim.notify('No change at cursor', vim.log.levels.INFO)
    end
    done()
  end)
end

return M
