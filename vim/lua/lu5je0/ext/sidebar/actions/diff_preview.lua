local state = require('lu5je0.ext.sidebar.state')
local config = require('lu5je0.ext.sidebar.config')
local ui = require('lu5je0.core.ui')
local env_keeper = require('lu5je0.ext.env-keeper')

local M = {}
local preview_winhighlight = 'Normal:Normal,NormalFloat:Normal,FloatBorder:Fg'

-- Diff windows/buffers live in per-tab state.diff_preview so two tabs
-- can each have their own diff visible without one overwriting the
-- other's window handles.

-- ── helpers ────────────────────────────────────────────────────────────

-- Quick binary heuristic: NUL byte in first 8KB.
local function bytes_look_binary(data)
  return data and data:find('\0', 1, true) ~= nil
end

local function read_worktree(abs_path, max_bytes)
  local stat = vim.uv.fs_stat(abs_path)
  if vim.fn.filereadable(abs_path) ~= 1 then
    return { lines = {}, kind = 'missing' }, stat
  end
  if stat and stat.size and stat.size > max_bytes then
    local message = string.format('[file too large: %d bytes, limit %d]', stat.size, max_bytes)
    return { lines = { message }, kind = 'too_large' }, stat
  end
  local fd = vim.uv.fs_open(abs_path, 'r', 438)
  if not fd then
    return { lines = {}, kind = 'missing' }, stat
  end
  local probe = vim.uv.fs_read(fd, 8192, 0)
  vim.uv.fs_close(fd)
  if bytes_look_binary(probe) then
    return { lines = { '[binary file]' }, kind = 'binary' }, stat
  end
  local ok, lines = pcall(vim.fn.readfile, abs_path)
  if not ok then
    return { lines = {}, kind = 'missing' }, stat
  end
  return { lines = lines, kind = 'text' }, stat
end

local function worktree_version(stat)
  if stat then
    return { stat.dev, stat.ino, stat.size, stat.mtime, stat.ctime }
  end
end

local function git_show_to_lines(spec, max_bytes, cb, cwd)
  -- spec is a `git show` argument like 'HEAD:path' or ':path'
  vim.system({ 'git', 'show', spec }, { text = true, cwd = cwd }, function(result)
    vim.schedule(function()
      if result.code ~= 0 or not result.stdout then
        cb({ lines = {}, kind = 'missing' })
        return
      end
      if #result.stdout > max_bytes then
        cb({ lines = { string.format('[file too large: %d bytes, limit %d]', #result.stdout, max_bytes) }, kind = 'too_large' })
        return
      end
      if bytes_look_binary(result.stdout:sub(1, 8192)) then
        cb({ lines = { '[binary file]' }, kind = 'binary' })
        return
      end
      local lines = vim.split(result.stdout, '\n', { plain = true })
      if #lines > 0 and lines[#lines] == '' then
        table.remove(lines)
      end
      cb({ lines = lines, kind = 'text' })
    end)
  end)
end

-- ── short HEAD cache ───────────────────────────────────────────────────

local _short_head_cache = {}
local function get_short_head(cwd, cb)
  if _short_head_cache[cwd] ~= nil then
    cb(_short_head_cache[cwd])
    return
  end
  vim.system({ 'git', 'rev-parse', '--short', 'HEAD' }, { text = true, cwd = cwd }, function(result)
    vim.schedule(function()
      local hash = ''
      if result.code == 0 and result.stdout then
        hash = (result.stdout:gsub('%s+$', ''))
      end
      _short_head_cache[cwd] = hash
      cb(hash)
    end)
  end)
end

function M.invalidate_short_head_cache()
  _short_head_cache = {}
end

-- ── diff target resolution ─────────────────────────────────────────────

--- Resolve what to put in the left/right diff buffers based on which section
--- the item belongs to.
---
--- Returns: { left = source, right = source, left_title = string, right_title = string }
--- where source = { kind = 'git_show'|'worktree'|'empty', spec = string|nil }
function M.resolve_diff_targets(item)
  local node = item.node
  local rel_path = node.rel_path or node.abs_path:sub(#vim.fn.getcwd() + 2)
  local section = item.section or node.section
  local xy = node.xy or '  '

  if section == 'untracked' or xy == '??' then
    return {
      left  = { kind = 'empty' },
      right = { kind = 'worktree', path = node.abs_path },
      left_title = ' (none) ',
      right_title = ' Working Tree ',
    }
  elseif section == 'staged' then
    return {
      left  = { kind = 'git_show', spec = 'HEAD:' .. rel_path },
      right = { kind = 'git_show', spec = ':' .. rel_path },
      left_title = ' HEAD ',
      right_title = ' Index ',
    }
  elseif section == 'unstaged' then
    return {
      left  = { kind = 'git_show', spec = ':' .. rel_path },
      right = { kind = 'worktree', path = node.abs_path },
      left_title = ' Index ',
      right_title = ' Working Tree ',
    }
  end
  if section == 'stash' and node.stash_ref then
    return {
      left  = { kind = 'git_show', spec = node.stash_ref .. '^:' .. rel_path },
      right = { kind = 'git_show', spec = node.stash_ref .. ':' .. rel_path },
      left_title = ' Parent ',
      right_title = ' ' .. node.stash_ref .. ' ',
    }
  end

  -- 'changes' (combined view) and any unknown section fall back to HEAD↔WT
  return {
    left  = { kind = 'git_show', spec = 'HEAD:' .. rel_path },
    right = { kind = 'worktree', path = node.abs_path },
    left_title = ' HEAD ',
    right_title = ' Working Tree ',
  }
end

local function fetch_source(source, max_bytes, cb, cwd)
  if source.kind == 'empty' then
    cb({ lines = {}, kind = 'text' })
  elseif source.kind == 'lines' then
    cb({ lines = source.lines, kind = 'text' })
  elseif source.kind == 'worktree' then
    cb(read_worktree(source.path, max_bytes))
  elseif source.kind == 'git_show' then
    git_show_to_lines(source.spec, max_bytes, cb, cwd)
  end
end

local function set_buffer_content(buf, lines, ft)
  local changed = vim.bo[buf].filetype ~= ft
  if changed and vim.b[buf].ts_highlight then
    vim.treesitter.stop(buf)
    vim.bo[buf].syntax = ''
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  if changed then
    vim.bo[buf].filetype = ft
    if ft ~= '' and ft ~= 'diff' then
      require('lu5je0.ext.treesiter').start_highlighting(buf)
    end
  end
end

local function set_dual_content(buf, data, path)
  local ft = data.kind == 'text' and vim.filetype.match({ filename = path }) or ''
  set_buffer_content(buf, data.lines, ft)
end

local function create_preview_buffer()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].modifiable = false
  return buf
end

local function shorten_name(name, width)
  if vim.fn.strdisplaywidth(name) <= width then return name end
  if width <= 3 then return string.rep('.', math.max(0, width)) end
  local chars = vim.fn.split(name, [[\zs]])
  local first, last = 1, #chars
  local budget, used = width - 3, 0
  while first <= last do
    local size = vim.fn.strdisplaywidth(chars[first])
    if used + size > budget / 2 then break end
    used = used + size
    first = first + 1
  end
  while last >= first do
    local size = vim.fn.strdisplaywidth(chars[last])
    if used + size > budget then break end
    used = used + size
    last = last - 1
  end
  return table.concat(chars, '', 1, first - 1) .. '...' .. table.concat(chars, '', last + 1)
end

-- A deletion belongs to the old snapshot, additions and context to the new one.
local function find_diff_row(rows, count, location)
  local closest, distance = nil, math.huge
  for i = 4, count do
    local row = rows[i]
    if row and row[1] == location[1] then
      local delta = math.abs(row[2] - location[2])
      if delta == 0 then return i, true end
      if delta < distance then
        closest, distance = i, delta
      end
    end
  end
  return closest, false
end

-- ── window management ──────────────────────────────────────────────────

local function dp(ts)
  return (ts or state.tab()).diff_preview
end

local function close_for(ts)
  local d = dp(ts)
  local windows = { d.win_left, d.win_right, d.win_single }
  -- Detach first so WinClosed does not treat a preview rebuild as a user close.
  d.win_left = nil
  d.win_right = nil
  d.buf_left = nil
  d.buf_right = nil
  d.win_single = nil
  d.buf_single = nil
  d.path = nil
  d.refresh = nil
  d.check_worktree = nil
  for _, win in pairs(windows) do
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end
end

local function cancel_fetch(ts)
  local d = dp(ts)
  d.generation = d.generation + 1
  if d.timer then d.timer:stop(); d.timer:close(); d.timer = nil end
end

function M.close(ts)
  ts = ts or state.tab()
  cancel_fetch(ts)
  dp(ts).on_close = nil
  close_for(ts)
end

function M.refresh()
  local d = dp()
  local win = d.win_single or d.win_left or d.win_right
  if not d.refresh or not win or not vim.api.nvim_win_is_valid(win) then
    return false
  end
  d.refresh()
  return true
end

function M.check_worktree()
  local check = dp().check_worktree
  if check then check() end
end

-- ── mode (single | dual) ───────────────────────────────────────────────

local VALID_MODES = { single = true, dual = true }

function M.get_mode()
  local mode = env_keeper.get('sidebar_diff_mode', 'dual')
  if not VALID_MODES[mode] then mode = 'dual' end
  return mode
end

function M.set_mode(mode)
  if not VALID_MODES[mode] then return end
  env_keeper.set('sidebar_diff_mode', mode)
end

function M.toggle_mode()
  local next_mode = M.get_mode() == 'dual' and 'single' or 'dual'
  M.set_mode(next_mode)
  return next_mode
end

function M.toggle_changes_only()
  local changes_only = not env_keeper.get('sidebar_diff_changes_only', false)
  env_keeper.set('sidebar_diff_changes_only', changes_only)
  return changes_only
end

function M.show(item, on_state_change)
  local node = item.node
  local targets = item.diff_targets
  local max_bytes = config.diff_max_bytes
  local cwd = item.repo_root or vim.fn.getcwd()
  -- Capture this tab's state so the async callbacks always write back
  -- into the originating tab even if the user switches tabs mid-fetch.
  local ts = state.tab()
  local tabpage = vim.api.nvim_get_current_tabpage()
  local source_idx = ts.active_tab_idx
  cancel_fetch(ts)
  local d = dp(ts)
  local generation = d.generation
  -- Reused windows close the preview that currently owns them.
  d.on_close = on_state_change

  local pending = targets.left_title:find('HEAD') and 3 or 2
  local left_data, right_data, head_short
  local unified_sources, unified_rows, hidden_cursor
  local right_version
  local checking_worktree = false
  local rendered = false
  local content_shown = false
  local timeout_timer

  local function owns_window(win)
    local d = dp(ts)
    return win == d.win_single or win == d.win_left or win == d.win_right
  end

  local function close_and_return()
    local current_generation = d.generation
    vim.schedule(function()
      if current_generation ~= d.generation then return end
      local on_close = d.on_close
      M.close(ts)
      if on_close then on_close(nil) end
      if ts.win and vim.api.nvim_win_is_valid(ts.win) then
        vim.api.nvim_set_current_win(ts.win)
      end
    end)
  end

  local function watch_close(win)
    vim.api.nvim_create_autocmd('WinClosed', {
      pattern = tostring(win),
      once = true,
      callback = function()
        if not owns_window(win) then return end
        -- Invalidate the fetch before its queued callback can recreate a closed preview.
        cancel_fetch(ts)
        if d.on_close then d.on_close(nil) end
        d.on_close = nil
        vim.schedule(function()
          if not owns_window(win) then return end
          close_for(ts)
          if ts.win and vim.api.nvim_win_is_valid(ts.win) then
            vim.api.nvim_set_current_win(ts.win)
          end
        end)
      end,
    })
  end

  local function toggle_mode_here()
    local next_mode = M.toggle_mode()
    vim.notify('Diff mode: ' .. next_mode, vim.log.levels.INFO)
    vim.schedule(function()
      if state.tab() == ts then
        M.refresh()
      end
    end)
  end

  local function toggle_changes_only_here()
    local changes_only = M.toggle_changes_only()
    M.refresh()
    vim.notify('Changes only: ' .. (changes_only and 'on' or 'off'), vim.log.levels.INFO)
  end

  local function bind_file_keys(buf)
    require('lu5je0.ext.sidebar.actions.file_ops').bind(buf, { '<leader>fe', '<leader>gs', '<leader>gL' }, function()
      local path = d.path
      if ts.win and vim.api.nvim_win_is_valid(ts.win) then vim.api.nvim_set_current_win(ts.win) end
      require('lu5je0.ext.sidebar.actions.preview').stop_for(ts)
      return path
    end)
  end

  local function set_title(win, label)
    local width = vim.api.nvim_win_get_width(win)
    local suffix = ' │' .. label
    if width - vim.fn.strdisplaywidth(suffix) < 6 then suffix = ' ' end
    local name = shorten_name(node.abs_path ~= '' and vim.fs.basename(node.abs_path) or '[No Name]', width - vim.fn.strdisplaywidth(suffix) - 1)
    vim.api.nvim_win_set_config(win, { title = ' ' .. name .. suffix, title_pos = 'center' })
  end

  local function open_dual(d)
    local gap = 2
    local total_width = math.floor(vim.o.columns * config.preview.width_percent / 100)
    local half_width = math.max(1, math.floor((total_width - gap) / 2))
    local height = math.max(1, math.floor(vim.o.lines * config.preview.height_percent / 100))
    local row = math.floor((vim.o.lines - height) / 2)
    local col_left = math.floor((vim.o.columns - total_width) / 2)
    local col_right = col_left + half_width + gap

    d.buf_left = create_preview_buffer()
    d.buf_right = create_preview_buffer()

    d.win_left = vim.api.nvim_open_win(d.buf_left, false, {
      relative = 'editor',
      row = row, col = col_left,
      width = half_width, height = height,
      style = 'minimal', border = 'single',
    })
    d.win_right = vim.api.nvim_open_win(d.buf_right, false, {
      relative = 'editor',
      row = row, col = col_right,
      width = half_width, height = height,
      style = 'minimal', border = 'single',
    })
    for _, win in ipairs({ d.win_left, d.win_right }) do
      vim.wo[win].winhighlight = preview_winhighlight .. ',DiffText:SidebarDiffText,DiffTextAdd:SidebarDiffText'
      vim.wo[win].wrap = false
      vim.wo[win].cursorline = false
      vim.wo[win].number = true
      vim.wo[win].relativenumber = false
      vim.wo[win].statuscolumn = ''
      watch_close(win)
    end

    for _, buf in ipairs({ d.buf_left, d.buf_right }) do
      bind_file_keys(buf)
      vim.b[buf].lu5je0_foldtext_async = true
      local bopts = { buffer = buf, nowait = true, silent = true }
      vim.keymap.set('n', 'q', close_and_return, bopts)
      vim.keymap.set('n', 'c', toggle_changes_only_here, bopts)
      vim.keymap.set('n', 'd', toggle_mode_here, bopts)
    end

    vim.keymap.set('n', '<c-l>', function()
      if d.win_right and vim.api.nvim_win_is_valid(d.win_right) then
        vim.api.nvim_set_current_win(d.win_right)
      end
    end, { buffer = d.buf_left, nowait = true, silent = true })
    vim.keymap.set('n', '<c-h>', function()
      if d.win_left and vim.api.nvim_win_is_valid(d.win_left) then
        vim.api.nvim_set_current_win(d.win_left)
      end
    end, { buffer = d.buf_right, nowait = true, silent = true })
  end

  local function update_dual(d, changes_only)
    if not content_shown then
      set_dual_content(d.buf_left, left_data, node.old_path or node.abs_path)
      set_dual_content(d.buf_right, right_data, node.abs_path)
      for _, win in ipairs({ d.win_left, d.win_right }) do
        vim.api.nvim_win_set_cursor(win, { 1, 0 })
        vim.wo[win].diff = true
        vim.wo[win].scrollbind = true
        vim.wo[win].foldmethod = 'diff'
      end
    end
    for _, win in ipairs({ d.win_left, d.win_right }) do
      vim.wo[win].foldlevel = changes_only and 0 or 99
      vim.wo[win].foldenable = changes_only
    end
  end

  local function unified_source(data, filename)
    return {
      kind = data.kind,
      lines = data.lines,
      text = #data.lines > 0 and (table.concat(data.lines, '\n') .. '\n') or '',
      filename = filename,
    }
  end

  local function build_unified_diff_lines(left, right, left_title, right_title, changes_only)
    local ok, diff_str = pcall(vim.text.diff, left.text, right.text, {
      algorithm = 'histogram',
      ctxlen = changes_only and 3 or math.max(#left.lines, #right.lines),
    })
    if not ok or not diff_str or diff_str == '' then
      return { '--- a' .. left_title, '+++ b' .. right_title, '', '-- No changes --' }
    end
    local lines = vim.split(diff_str, '\n', { plain = true })
    if #lines > 0 and lines[#lines] == '' then table.remove(lines) end
    table.insert(lines, 1, '+++ b' .. right_title)
    table.insert(lines, 1, '--- a' .. left_title)
    return lines
  end

  local function open_single(d)
    local width = math.max(1, math.floor(vim.o.columns * config.preview.width_percent / 100))
    local height = math.max(1, math.floor(vim.o.lines * config.preview.height_percent / 100))
    local row = math.floor((vim.o.lines - height) / 2)
    local col = math.floor((vim.o.columns - width) / 2)

    local buf = create_preview_buffer()
    bind_file_keys(buf)
    d.buf_single = buf
    d.win_single = vim.api.nvim_open_win(buf, false, {
      relative = 'editor',
      row = row, col = col,
      width = width, height = height,
      style = 'minimal', border = 'single',
    })
    vim.wo[d.win_single].wrap = false
    vim.wo[d.win_single].cursorline = false
    vim.wo[d.win_single].number = true
    vim.wo[d.win_single].relativenumber = false
    vim.wo[d.win_single].statuscolumn = ''
    vim.wo[d.win_single].signcolumn = 'no'
    vim.wo[d.win_single].foldcolumn = '0'
    vim.wo[d.win_single].winhighlight = preview_winhighlight

    local bopts = { buffer = buf, nowait = true, silent = true }
    vim.keymap.set('n', 'q', close_and_return, bopts)
    vim.keymap.set('n', 'd', toggle_mode_here, bopts)
    vim.keymap.set('n', 'c', toggle_changes_only_here, bopts)
    watch_close(d.win_single)
  end

  local function update_single(d, changes_only, left_title)
    local view, location
    if content_shown and unified_sources then
      view = vim.api.nvim_win_call(d.win_single, vim.fn.winsaveview)
      location = unified_rows[view.lnum] or (view.lnum > 3 and unified_rows[view.lnum + 1])
      if hidden_cursor and view.lnum == hidden_cursor.row and view.col == hidden_cursor.col then
        location, view.col = hidden_cursor.location, hidden_cursor.original_col
      end
    end
    hidden_cursor = nil
    unified_sources = unified_sources or {
      unified_source(left_data, node.old_path or node.abs_path),
      unified_source(right_data, node.abs_path),
    }
    local lines = build_unified_diff_lines(
      unified_sources[1], unified_sources[2], left_title, targets.right_title, changes_only
    )
    set_buffer_content(d.buf_single, lines, 'diff')
    unified_rows = require('lu5je0.ext.git.common.unified-diff-highlight').apply(d.buf_single, lines, unified_sources)
    if not content_shown then
      vim.api.nvim_win_set_cursor(d.win_single, { 1, 0 })
    elseif location then
      local row, exact = find_diff_row(unified_rows, #lines, location)
      if not row then return end
      view.topline = math.max(1, view.topline + row - view.lnum)
      view.lnum = row
      vim.api.nvim_win_call(d.win_single, function() vim.fn.winrestview(view) end)
      if not exact then
        -- A hidden context line can be restored on the next toggle unless the user moves.
        hidden_cursor = { row = row, col = vim.api.nvim_win_get_cursor(d.win_single)[2], location = location, original_col = view.col }
      end
    end
  end

  local render_preview
  local function check_worktree()
    if not rendered or checking_worktree then return end
    checking_worktree = true
    vim.uv.fs_stat(targets.right.path, vim.schedule_wrap(function(err, stat)
      checking_worktree = false
      if generation ~= d.generation or vim.api.nvim_get_current_tabpage() ~= tabpage
        or ts.active_tab_idx ~= source_idx then return end
      if err and err:sub(1, 6) ~= 'ENOENT' and err:sub(1, 7) ~= 'ENOTDIR' then return end
      if vim.deep_equal(right_version, worktree_version(stat)) then return end

      right_data, stat = read_worktree(targets.right.path, max_bytes)
      right_version = worktree_version(stat)
      unified_sources = nil
      if d.buf_right then
        set_dual_content(d.buf_right, right_data, node.abs_path)
      end
      render_preview()
    end))
  end

  render_preview = function()
    if generation ~= dp(ts).generation or vim.api.nvim_get_current_tabpage() ~= tabpage or ts.active_tab_idx ~= source_idx then return end
    local d = dp(ts)
    local single = M.get_mode() == 'single'
    local existing = single and d.win_single or (not single and d.win_left)
    local changes_only = env_keeper.get('sidebar_diff_changes_only', false)

    -- Augment HEAD title with short hash when appropriate.
    local left_title = targets.left_title
    if left_title:find('HEAD') and head_short and head_short ~= '' then
      left_title = left_title:gsub('HEAD', 'HEAD (' .. head_short .. ')')
    end

    local restore_focus = false
    local reuse = existing and vim.api.nvim_win_is_valid(existing)
      and (single or (d.win_right and vim.api.nvim_win_is_valid(d.win_right)))
    if not reuse then
      restore_focus = owns_window(vim.api.nvim_get_current_win())
      close_for(ts)
      ui.close_current_popup()
      content_shown = false
      if single then
        open_single(d)
      else
        unified_rows, hidden_cursor = nil, nil
        open_dual(d)
      end
    end
    if not content_shown then
      d.path = node.abs_path
      if single then
        set_title(d.win_single, left_title .. '→' .. targets.right_title)
      else
        set_title(d.win_left, left_title)
        set_title(d.win_right, targets.right_title)
      end
    end
    if rendered then
      if single then
        update_single(d, changes_only, left_title)
      else
        update_dual(d, changes_only)
      end
      content_shown = true
    end
    d.refresh = render_preview
    d.check_worktree = targets.right.kind == 'worktree' and check_worktree or nil
    if on_state_change then on_state_change('diff') end
    if restore_focus then
      vim.api.nvim_set_current_win(d.win_single or d.win_left)
    end
  end

  local function maybe_render()
    if generation ~= dp(ts).generation or pending > 0 or rendered then
      return
    end
    if timeout_timer then
      pcall(function()
        timeout_timer:stop()
      end)
      pcall(function()
        timeout_timer:close()
      end)
      timeout_timer = nil
      dp(ts).timer = nil
    end
    rendered = true
    left_data = left_data or { lines = { '[fetch timed out]' }, kind = 'missing' }
    right_data = right_data or { lines = { '[fetch timed out]' }, kind = 'missing' }
    render_preview()
  end

  -- Worktree-binary fast path: if both sides would resolve to a binary file,
  -- skip the diff and fall back to plain preview.
  if targets.right.kind == 'worktree' and vim.fn.filereadable(node.abs_path) == 1 then
    local fd = vim.uv.fs_open(node.abs_path, 'r', 438)
    if fd then
      local probe = vim.uv.fs_read(fd, 8192, 0)
      vim.uv.fs_close(fd)
      if bytes_look_binary(probe) then
        close_for(ts)
        if on_state_change then on_state_change('file') end
        ui.preview(node.abs_path, function()
          if on_state_change then on_state_change(nil) end
        end, config.preview)
        return
      end
    end
  end

  render_preview()
  if generation ~= dp(ts).generation then return end

  -- Fallback: if any vim.system callback is lost, render after 5s with
  -- the data we have so the diff floats never hang.
  timeout_timer = vim.uv.new_timer()
  dp(ts).timer = timeout_timer
  if timeout_timer then
    timeout_timer:start(5000, 0, vim.schedule_wrap(function()
      if generation ~= dp(ts).generation then return end
      pcall(function() timeout_timer:close() end)
      timeout_timer = nil
      dp(ts).timer = nil
      if rendered then return end
      pending = 0
      maybe_render()
    end))
  end

  fetch_source(targets.left, max_bytes, function(data)
    left_data = data
    pending = pending - 1
    maybe_render()
  end, cwd)
  fetch_source(targets.right, max_bytes, function(data, stat)
    right_data = data
    right_version = worktree_version(stat)
    pending = pending - 1
    maybe_render()
  end, cwd)

  if targets.left_title:find('HEAD') then
    get_short_head(cwd, function(hash)
      head_short = hash
      pending = pending - 1
      maybe_render()
    end)
  end
end

return M
