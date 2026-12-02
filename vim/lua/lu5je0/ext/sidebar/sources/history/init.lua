local state = require('lu5je0.ext.sidebar.state')
local config = require('lu5je0.ext.sidebar.config')
local filter_prompt = require('lu5je0.ext.sidebar.filter_prompt')
local lifecycle = require('lu5je0.ext.sidebar.lifecycle')
local folds = require('lu5je0.ext.sidebar.folds')
local source_base = require('lu5je0.ext.sidebar.source_base')
local view = require('lu5je0.ext.sidebar.view')
local model = require('lu5je0.ext.sidebar.sources.history.model')
local author_filter = require('lu5je0.ext.sidebar.sources.history.author_filter')
local selection = require('lu5je0.ext.git.common.commit-selection')
local git_style = require('lu5je0.ext.sidebar.git_style')
local parser = require('lu5je0.ext.sidebar.sources.git_changes.parser')
local M = { preview_kind = 'diff' }
local spec = { id = 'history' }
M._spec = spec

local function visible(ts, tabpage)
  return vim.api.nvim_get_current_tabpage() == tabpage and ts.active_tab_idx == config.tab_idx('history') and ts.win and vim.api.nvim_win_is_valid(ts.win)
end
local function current_item()
  local item = view.current_item(state.history.display_items)
  return item and item.node and item
end
local function copy_path_field(field)
  local item = current_item()
  if item and item.node.abs_path then
    local value = item.node[field]
    require('lu5je0.core.clipboard').set(value)
    print('Copied: ' .. value)
  end
end
local function item_key(item)
  return item and item.node and item.node.commit.hash
end

local function is_merge(commit)
  return (commit.parents or ''):find('%S+%s+%S+') ~= nil
end

local function filter_header(h)
  return filter_prompt.header(h, h.author_filter)
end

function spec.build(h, ctx)
  if ctx and ctx.header_only then
    return {}, filter_header(h)
  end
  local roots = {}
  local index_to_render = ctx and ctx.commit_idx
  for index = index_to_render or 1, index_to_render or #h.commits do
    local commit = h.commits[index]
    local function file_tree(owner, group)
      local files, by_path = {}, {}
      for file_index, file in ipairs(owner.files) do
        local xy = file.status == '??' and '??' or (file.status:sub(1, 1) .. ' ')
        files[#files + 1] = { path = file.path, old_path = file.old_path, xy = xy, x = xy:sub(1, 1), y = xy:sub(2, 2) }
        by_path[file.path] = file_index
      end
      local nodes = parser.files_to_tree_nodes(files, owner.expanded_dirs, 'history', h.repo_root, owner.expand_dirs)
      local function annotate(children)
        for _, node in ipairs(children) do
          node.commit, node.commit_idx = commit, index
          node.parent_group = group
          node.file_idx = by_path[node.rel_path]
          if node.children then
            annotate(node.children)
          end
        end
      end
      annotate(nodes)
      return nodes
    end
    local children = {}
    if commit.expanded then
      local groups = model.parent_diffs(commit)
      if #groups == 0 then
        children = file_tree(commit)
      else
        for _, group in ipairs(groups) do
          local nodes = group.expanded and file_tree(group, group) or {}
          if group.expanded and #nodes == 0 then
            local message = group.error or (group.loaded and 'No changes' or 'Loading changes…')
            nodes = { { name = message:gsub('[\r\n]+', ' '), type = 'message', commit = commit, commit_idx = index, parent_group = group } }
          end
          children[#children + 1] = {
            name = string.format('Parent %d · %s', group.index, group.hash:sub(1, 7)),
            type = 'directory',
            _is_section = true,
            _is_parent = true,
            expanded = group.expanded,
            children = nodes,
            commit = commit,
            commit_idx = index,
            parent_group = group,
          }
        end
      end
    end
    roots[#roots + 1] = {
      name = commit.short_hash .. ' ' .. commit.message,
      type = 'directory',
      _is_section = true,
      expanded = commit.expanded,
      children = children,
      commit = commit,
      commit_idx = index,
      graph = h.graph_enabled and h.graph_rows and h.graph_rows[index] or nil,
    }
  end
  return roots, not index_to_render and filter_header(h) or nil
end

function spec.render_opts()
  local opts = git_style.tree_options()
  local get_dir_icon = opts.get_dir_icon
  opts.get_dir_icon = function(node)
    if node.graph then
      return node.graph.text
    end
    return get_dir_icon(node)
  end
  local info = vim.fn.getwininfo(state.win)[1]
  opts.name_width = info and (info.width - info.textoff) or 48
  opts.dir_suffix = function(node)
    if node._is_section and not node._is_parent and not node.expanded then
      return node.commit.date:sub(6, 10), is_merge(node.commit) and 'SidebarHistoryMerge' or 'SidebarHistoryDate'
    end
  end
  opts.item_data = function(node)
    return { type = node._is_parent and 'parent' or (node._is_section and 'commit' or (node.type == 'directory' and 'dir' or node.type)), commit_idx = node.commit_idx, file_idx = node.file_idx }
  end
  opts.node_hl = function(node)
    if node._is_parent then
      return 'SidebarHistoryParent'
    end
    if node.type == 'message' then
      return 'Comment'
    end
    if node._is_section then
      return 'SidebarHistoryCommit'
    end
    if node.xy then
      return git_style.file_name_hl(node.xy)
    end
  end
  return opts
end

function spec.decorate(h, lines, items, highlights, _virt_texts, ctx)
  if ctx and ctx.header_only then
    return
  end
  if #h.commits > 0 then
    local commits = {}
    for _, item in ipairs(items) do
      if item.type == 'commit' then
        commits[item.line_idx] = item
      end
    end
    -- Split the renderer's spans instead of stacking equal-priority colors.
    -- Overlapping icon/name highlights otherwise win inconsistently by row.
    local extra = {}
    for _, hl in ipairs(highlights) do
      local item = commits[hl.line]
      if item and hl.hl == 'SidebarHistoryCommit' then
        local graph = item.node.graph
        if hl.col_start == 0 then
          if graph then
            for _, span in ipairs(graph.spans) do
              extra[#extra + 1] = {
                line = hl.line,
                col_start = hl.col_start + span.first,
                col_end = hl.col_start + span.last,
                hl = span.color == -1 and 'SidebarHistoryGraphCommit' or ('SidebarHistoryGraph' .. span.color),
              }
            end
            hl.col_end = hl.col_start
          else
            hl.hl = 'SidebarHistoryArrow'
          end
        else
          local last = math.min(hl.col_end, hl.col_start + #item.node.commit.short_hash)
          local merge = is_merge(item.node.commit)
          extra[#extra + 1] = { line = hl.line, hl = merge and 'SidebarHistoryMerge' or 'SidebarHistoryHash', col_start = hl.col_start, col_end = last }
          if merge then
            hl.hl = 'SidebarHistoryMerge'
          end
          hl.col_start = last
        end
      end
    end
    vim.list_extend(highlights, extra)
    return
  end
  local message = h.loading and 'Loading history…' or h.error or (h.author_filter and 'No commits match the author filter') or (h.repo_root and 'No commits' or 'Not in a Git repository')
  highlights[#highlights + 1] = { line = #lines, hl = 'Comment', col_start = 0, col_end = -1 }
  lines[#lines + 1] = '  ' .. message:gsub('[\r\n]+', ' ')
end

function spec.post_flush(h)
  if h.refresh_selection then
    h.refresh_selection()
  end
end

local function redraw(ts, tabpage, commit)
  if not visible(ts, tabpage) then
    return
  end
  local h = ts.history
  if commit then
    local items = h.display_items
    for row, item in ipairs(items) do
      if item.type == 'commit' and item.node.commit == commit then
        local last = row
        while items[last + 1] and items[last + 1].node.commit == commit do
          last = last + 1
        end
        source_base.render(spec, { commit_idx = item.commit_idx }, row - 1, last)
        break
      end
    end
  else
    source_base.render(spec)
  end
  if h.pending_jump_sha then
    for line, item in ipairs(h.display_items) do
      local commit = item.node and item.node.commit
      if commit and commit.hash:sub(1, #h.pending_jump_sha) == h.pending_jump_sha then
        if not h.pending_jump_file or (item.node.rel_path == h.pending_jump_file or item.node.old_path == h.pending_jump_file) then
          vim.api.nvim_win_set_cursor(ts.win, { line, 0 })
          h.pending_jump_sha, h.pending_jump_file = nil, nil
          break
        end
      end
    end
    if h.pending_jump_sha and not h.loading and not next(h.merge_jobs) then
      vim.notify('Commit or file not found in loaded history', vim.log.levels.WARN)
      h.pending_jump_sha, h.pending_jump_file = nil, nil
    end
  end
end

local function find_row(items, old)
  if not old or not old.node then
    return
  end
  local node = old.node
  local commit_row
  for row, item in ipairs(items) do
    local candidate = item.node
    if candidate and candidate.commit == node.commit then
      local same_path = candidate.abs_path == node.abs_path or (node.abs_path and view.item_has_path(item, node.abs_path))
      if item.type == old.type and candidate.parent_group == node.parent_group and same_path then
        return row
      end
      if item.type == 'commit' then
        commit_row = row
      end
    end
  end
  return commit_row
end

local function redraw_preserving_view(ts, tabpage, commit)
  if not visible(ts, tabpage) then
    return
  end
  local h = ts.history
  if h.pending_jump_sha then
    redraw(ts, tabpage, commit)
    return
  end
  vim.api.nvim_win_call(ts.win, function()
    local view = vim.fn.winsaveview()
    local cursor, top = h.display_items[view.lnum], h.display_items[view.topline]
    redraw(ts, tabpage, commit)
    view.lnum = find_row(h.display_items, cursor) or view.lnum
    view.topline = find_row(h.display_items, top) or view.topline
    vim.fn.winrestview(view)
  end)
end

local function load_merge(ts, tabpage, commit)
  model.load_merge(ts.history, commit, function()
    redraw_preserving_view(ts, tabpage, commit)
  end)
end

local function resume_merges(ts, tabpage)
  for _, commit in ipairs(ts.history.commits) do
    if commit.expanded then
      load_merge(ts, tabpage, commit)
    end
  end
end

local function load(opts)
  local ts, tabpage = state.tab(), vim.api.nvim_get_current_tabpage()
  local h = ts.history
  if not h.repo_root then
    return
  end
  require('lu5je0.ext.sidebar.actions.preview').stop()
  local keep_view = opts and opts.all and h.loaded
  model.load(h, h.repo_root, opts, function()
    if not visible(ts, tabpage) then
      return
    end
    if keep_view and not h.pending_jump_sha then
      if h.error then
        vim.notify(h.error, vim.log.levels.WARN)
        return
      end
      redraw_preserving_view(ts, tabpage)
      return
    end
    if h.pending_jump_sha and h.pending_jump_file then
      for _, commit in ipairs(h.commits) do
        if commit.hash:sub(1, #h.pending_jump_sha) == h.pending_jump_sha then
          commit.expanded = true
          load_merge(ts, tabpage, commit)
        end
      end
    end
    redraw(ts, tabpage)
  end)
  if keep_view then
    resume_merges(ts, tabpage)
  else
    redraw(ts, tabpage)
  end
end

local function setup_selection()
  local ts, tabpage = state.tab(), vim.api.nvim_get_current_tabpage()
  local h = ts.history
  h.log_buf, h.log_win = ts.buf, ts.win
  h.is_visible = function()
    return visible(ts, tabpage)
  end
  -- Selection actions are installed by the source keymap dispatcher.
  selection.setup(h, item_key, function() end, { manual_refresh = true, map = function() end })
end

function M.render()
  local h = state.history
  setup_selection()
  h.repo_root = h.repo_root or vim.fs.root(vim.fn.getcwd(), '.git')
  if h.repo_root and not h.loaded and not h.loading then
    load()
  else
    redraw(state.tab(), vim.api.nvim_get_current_tabpage())
  end
end

function M.enter(_ctx, opts)
  local jump = opts and opts.history
  if jump and jump.jump_to_sha then
    local h = state.history
    filter_prompt.close(h)
    h.author_filter = nil
    h.pending_jump_sha = jump.jump_to_sha
    h.pending_jump_file = jump.jump_to_file and jump.jump_to_file:gsub('^' .. vim.pesc(h.repo_root .. '/'), '')
    setup_selection()
    load(jump)
  else
    M.render()
  end
  resume_merges(state.tab(), vim.api.nvim_get_current_tabpage())
end
M.on_resize = M.render

function M.status()
  local h = state.history
  if h.loading then
    return 'History · loading'
  end
  local count = selection.count(h)
  local filter_label = h.author_filter and (' · Author: ' .. h.author_filter:gsub('%%', '%%%%')) or ''
  return string.format('History · %d commits%s%s', #h.commits, count > 0 and (' · ' .. count .. ' selected') or '', filter_label)
end

function M.open(opts)
  opts = opts or {}
  local path = vim.fn.expand('%:p')
  local root = vim.fs.root(path ~= '' and path or vim.fn.getcwd(), '.git')
  if not root then
    vim.notify('Not in a git repository', vim.log.levels.WARN)
    return
  end
  local h = state.history
  if root ~= h.repo_root then
    filter_prompt.close(h)
    model.cancel(h)
    h.loaded, h.author_filter = false, nil
  end
  h.repo_root = root
  require('lu5je0.ext.sidebar').open_tab(config.tab_idx('history'), { no_toggle = true, history = opts })
end

function M.leave(ctx)
  local ts = ctx.state
  filter_prompt.close(ts.history)
  model.cancel(ts.history)
  if ts.buf and vim.api.nvim_buf_is_valid(ts.buf) then
    vim.api.nvim_buf_clear_namespace(ts.buf, vim.api.nvim_create_namespace('git_commit_selection'), 0, -1)
  end
end

function M.dispose(ctx)
  filter_prompt.close(ctx.state.history)
  model.cancel(ctx.state.history)
end

function M.on_directory_changed(ts, cwd)
  local root = vim.fs.root(cwd, '.git')
  local h = ts.history
  if h.repo_root == root then
    return
  end
  filter_prompt.close(h)
  model.cancel(h)
  h.repo_root, h.loaded, h.error = root, false, nil
  h.author_filter = nil
  h.commits, h.selected_commits = {}, {}
  h.graph_rows = nil
end

local function set_expanded(item, expanded)
  local node = item.node
  if node._is_parent then
    node.parent_group.expanded = expanded
  elseif node._is_section then
    node.commit.expanded = expanded
  else
    local owner = node.parent_group or node.commit
    owner.expanded_dirs = owner.expanded_dirs or {}
    owner.expanded_dirs[node.abs_path] = expanded
    if expanded then
      while node.children and #node.children == 1 and node.children[1].type == 'directory' do
        node = node.children[1]
        owner.expanded_dirs[node.abs_path] = true
      end
    elseif item.dir_chain then
      for _, dir in ipairs(item.dir_chain) do
        owner.expanded_dirs[dir.abs_path] = false
      end
    end
  end
end

local function set_owner_dirs(owner, expanded)
  owner.expanded_dirs = {}
  owner.expand_dirs = expanded
end

local function set_commit_children(commit, expanded)
  set_owner_dirs(commit, expanded)
  for _, group in ipairs(model.parent_diffs(commit)) do
    group.expanded = expanded
    set_owner_dirs(group, expanded)
  end
end

local function set_directory_folds(node, roots, expanded)
  local owner = node.parent_group or node.commit
  owner.expanded_dirs = owner.expanded_dirs or {}
  folds.set_subtree(roots, expanded, function(dir) owner.expanded_dirs[dir.abs_path] = expanded end)
end

local function open_file(item)
  local path = item and item.node.abs_path
  if path and vim.uv.fs_stat(path) then
    require('lu5je0.ext.sidebar.window').open_file(path)
  end
end
spec.open = {
  keep_cursor = function(item)
    return item.type == 'commit' or item.type == 'parent'
  end,
  is_expandable = function(item)
    return item.node and item.node.type == 'directory'
  end,
  is_expanded = function(item)
    return item.node.expanded
  end,
  expand = function(item)
    set_expanded(item, true)
    load_merge(state.tab(), vim.api.nvim_get_current_tabpage(), item.node.commit)
  end,
  on_already_expanded = function(_, line)
    vim.api.nvim_win_set_cursor(state.win, { math.min(line + 1, #state.history.display_items), 0 })
  end,
  on_file = open_file,
}
spec.close = {
  is_closeable = function(item)
    local node = item.node
    return node and node.type == 'directory' and node.expanded
  end,
  close = function(item)
    set_expanded(item, false)
  end,
  subtree = function(item, root)
    local node = item.node
    if item.type == 'commit' then
      node.commit.expanded = false
      set_commit_children(node.commit, false)
    elseif item.type == 'parent' then
      node.parent_group.expanded = false
      set_owner_dirs(node.parent_group, false)
    else
      set_directory_folds(node, { root }, false)
    end
  end,
}
local function redraw_current_commit()
  local item = current_item()
  redraw(state.tab(), vim.api.nvim_get_current_tabpage(), item.node.commit)
end

function M.open_node()
  source_base.open_node(spec, redraw_current_commit)
end
function M.close_node()
  source_base.close_node(spec, redraw_current_commit)
end

local function open_folds(whole_commit)
  local item = current_item()
  if not item or (not whole_commit and item.node.type ~= 'directory') then return end
  local node = item.node
  local ts, tabpage = state.tab(), vim.api.nvim_get_current_tabpage()
  local commit = node.commit
  if whole_commit or item.type == 'commit' then
    commit.expanded = true
    set_commit_children(commit, true)
    load_merge(ts, tabpage, commit)
  elseif item.type == 'parent' then
    local group = node.parent_group
    group.expanded = true
    set_owner_dirs(group, true)
    load_merge(ts, tabpage, commit)
  else
    set_directory_folds(node, { node }, true)
  end
  redraw_preserving_view(ts, tabpage, commit)
end

local function collapse_all()
  local ts = state.tab()
  for _, commit in ipairs(ts.history.commits) do commit.expanded = false end
  redraw_preserving_view(ts, vim.api.nvim_get_current_tabpage())
end

M.folds = {
  open = function() source_base.open_node(spec, redraw_current_commit, true) end,
  close = M.close_node,
  open_recursive = function() open_folds(false) end,
  close_subtree = function() source_base.close_subtree(spec, redraw_current_commit) end,
  expand_all = function() open_folds(true) end,
  collapse_all = collapse_all,
}

function M.toggle_graph()
  local h = state.history
  h.graph_enabled = not h.graph_enabled
  if h.graph_enabled then
    model.prepare_graph(h)
  end
  M.render()
end

function M.preview_item()
  local item = current_item()
  if item and item.type == 'commit' then
    local commit = item.node.commit
    local lines = { 'commit ' .. commit.hash, 'Author: ' .. commit.author, 'Date:   ' .. commit.date }
    if commit.parents and commit.parents ~= '' then
      lines[#lines + 1] = 'Parents: ' .. commit.parents
    end
    lines[#lines + 1] = ''
    lines[#lines + 1] = commit.message
    lines[#lines + 1] = ''
    local groups = model.parent_diffs(commit)
    local owners = #groups > 0 and groups or { commit }
    for _, owner in ipairs(owners) do
      if owner.hash ~= commit.hash then
        lines[#lines + 1] = string.format('Parent %d · %s', owner.index, owner.hash:sub(1, 7))
      end
      lines[#lines + 1] = #groups > 0 and (owner.error or (owner.loaded and string.format('Files changed (%d)', #owner.files) or 'Expand merge to load changes'))
        or string.format('Files changed (%d)', #owner.files)
      for _, file in ipairs(owner.files) do
        local path = file.old_path and (file.old_path .. ' → ' .. file.path) or file.path
        lines[#lines + 1] = '  ' .. file.status .. '  ' .. path
      end
    end
    return { preview_kind = 'text', title = 'Commit ' .. commit.short_hash, lines = lines }
  end
  if not item or item.type ~= 'file' then
    return
  end
  local node, commit = item.node, item.node.commit
  local file = (node.parent_group or commit).files[item.file_idx]
  local parent = node.parent_group and node.parent_group.hash or (commit.parents and commit.parents:match('%x+'))
  local status = file.status:sub(1, 1)
  local targets = {
    left = parent and status ~= 'A' and { kind = 'git_show', spec = parent .. ':' .. (file.old_path or file.path) } or { kind = 'empty' },
    right = status ~= 'D' and { kind = 'git_show', spec = commit.hash .. ':' .. file.path } or { kind = 'empty' },
    left_title = parent and (' ' .. parent:sub(1, 7) .. ' ') or ' (none) ',
    right_title = ' ' .. commit.short_hash .. ' ',
  }
  return { node = node, diff_targets = targets, repo_root = state.history.repo_root }
end

local function mark(visual)
  local h = state.history
  local first, last
  if visual then
    first, last = selection.visual_range(h)
  else
    first = vim.api.nvim_win_get_cursor(state.win)[1]
    last = first
  end
  local keys = selection.keys(h, item_key, first, last)
  local selected = false
  for _, key in ipairs(keys) do
    selected = selected or not h.selected_commits[key]
  end
  for _, key in ipairs(keys) do
    h.selected_commits[key] = selected or nil
  end
  if h.refresh_selection then
    h.refresh_selection()
  end
end
local function show_selected(visual)
  local h = state.history
  local first, last
  if visual then
    first, last = selection.visual_range(h)
  end
  local keys = selection.keys(h, item_key, first, last)
  if #keys == 0 then
    return false
  end
  local by_key, commits = {}, {}
  for _, commit in ipairs(h.commits) do
    by_key[commit.hash] = commit
  end
  for _, key in ipairs(keys) do
    commits[#commits + 1] = vim.deepcopy(by_key[key])
  end
  local opts = require('lu5je0.ext.git.common.net-diff').project(commits, h.repo_root)
  local keeper = require('lu5je0.misc.env-keeper')
  opts.mode = require('lu5je0.ext.sidebar.actions.diff_preview').get_mode()
  opts.changes_only = keeper.get('sidebar_diff_changes_only', false)
  require('lu5je0.ext.git.common.selected-diff').open(opts)
  return true
end

function M.keymaps()
  local preview = require('lu5je0.ext.sidebar.actions.preview')
  local diff_preview = require('lu5je0.ext.sidebar.actions.diff_preview')
  return {
    {
      'f',
      function()
        preview.stop()
        local ctx = lifecycle.capture()
        local h = ctx.state.history
        if not h.repo_root then return end
        filter_prompt.open(ctx, spec, h.author_filter, function(query)
          query = vim.trim(query:gsub('[%z\r\n]', ' '))
          local filter = query ~= '' and query or nil
          if filter ~= h.author_filter then
            h.author_filter = filter
            h.pending_jump_sha, h.pending_jump_file = nil, nil
            load()
            return true
          end
        end, author_filter.setup_completion)
      end,
      desc = 'Filter by author name or email',
    },
    { 'l', M.open_node, desc = 'Open node' },
    {
      '<cr>',
      function()
        if not show_selected(false) then
          M.open_node()
        end
      end,
      desc = 'Open / view selected commits',
    },
    { 'h', M.close_node, desc = 'Close node' },
    { 'yn', function() copy_path_field('name') end, desc = 'Copy name' },
    { 'yp', function() copy_path_field('abs_path') end, desc = 'Copy absolute path' },
    { '<space>', preview.toggle, desc = 'Preview' },
    { '<space><space>', preview.enter, desc = 'Enter preview' },
    { 'gG', M.toggle_graph, desc = 'Toggle Tig commit graph' },
    {
      'd',
      function()
        diff_preview.toggle_mode()
        preview.refresh()
      end,
      desc = 'Toggle diff mode',
    },
    {
      'c',
      function()
        diff_preview.toggle_changes_only()
        preview.refresh()
      end,
      desc = 'Toggle changes-only',
    },
    {
      'm',
      function()
        mark(false)
      end,
      desc = 'Mark commit',
    },
    {
      'm',
      function()
        mark(true)
      end,
      mode = 'x',
      desc = 'Mark commits',
    },
    {
      'U',
      function()
        state.history.selected_commits = {}
        M.render()
      end,
      desc = 'Clear selection',
    },
    {
      '<cr>',
      function()
        show_selected(true)
      end,
      mode = 'x',
      desc = 'View selected commits',
    },
    {
      'r',
      function()
        load()
      end,
      desc = 'Refresh',
    },
    {
      'ga',
      function()
        load { all = true }
      end,
      desc = 'Load all commits',
    },
    {
      'K',
      function()
        local item = current_item()
        if item then
          local c = item.node.commit
          require('lu5je0.ext.git.common.help').show_help('Commit', { c.hash, c.date .. '  ' .. c.author, '', c.message })
        end
      end,
      desc = 'Commit details',
    },
  }
end
return M
