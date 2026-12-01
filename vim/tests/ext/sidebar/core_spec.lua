-- Sidebar tests: pure logic units that don't require an open sidebar window.
-- Usage: cd vim && nvim --headless -u NONE -l tests/ext/sidebar/core_spec.lua

local repo_root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h:h:h')
vim.opt.runtimepath:prepend(repo_root .. '/vim')

local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h') .. '/helpers.lua')
local r = h.make_runner()

local files = require('lu5je0.ext.sidebar.sources.files')
local render = require('lu5je0.ext.sidebar.render')
local config = require('lu5je0.ext.sidebar.config')

-- ============================================================================
-- group: git status parsing
-- ============================================================================

r.group('git status parsing')

r.run('untracked file produces SidebarGitNew', function()
  local map = files._build_git_status_map('?? new.txt\0')
  r.assert_eq(map['new.txt'].xy, '??')
  r.assert_eq(map['new.txt'].hl, 'SidebarGitNew')
  r.assert_eq(map['new.txt'].glyph, config.files.git_glyphs.untracked)
end)

r.run('staged add produces SidebarGitStaged', function()
  local map = files._build_git_status_map('A  staged.txt\0')
  r.assert_eq(map['staged.txt'].hl, 'SidebarGitStaged')
end)

r.run('unstaged modification produces SidebarGitDirty', function()
  local map = files._build_git_status_map(' M dirty.txt\0')
  r.assert_eq(map['dirty.txt'].hl, 'SidebarGitDirty')
end)

r.run('rename consumes the next NUL entry as old path', function()
  -- `git status -z` for renames emits: "R  new\0old\0"
  local map = files._build_git_status_map('R  new.txt\0old.txt\0?? other.txt\0')
  r.assert_eq(map['new.txt'].hl, 'SidebarGitDirty')
  -- old.txt is the rename source, must NOT be parsed as its own entry
  r.assert_eq(map['old.txt'], nil)
  -- the next real entry continues to parse correctly
  r.assert_eq(map['other.txt'].hl, 'SidebarGitNew')
  -- and the parser must not have advanced into "old.txt" producing phantom keys
  local keys = {}
  for k in pairs(map) do keys[#keys + 1] = k end
  table.sort(keys)
  r.assert_eq(table.concat(keys, ','), 'new.txt,other.txt')
end)

r.run('directory aggregation picks highest priority among children', function()
  -- Dirty (priority 1) wins over New (2) wins over Staged (3)
  local map = files._build_git_status_map(table.concat({
    'A  pkg/staged.txt',
    '?? pkg/new.txt',
    ' M pkg/dirty.txt',
    '',
  }, '\0'))
  r.assert_eq(map['pkg/'].hl, 'SidebarGitDirty')
end)

r.run('directory aggregation excludes ignored files', function()
  local map = files._build_git_status_map(table.concat({
    '!! pkg/ignored.txt',
    'A  pkg/staged.txt',
    '',
  }, '\0'))
  r.assert_eq(map['pkg/'].hl, 'SidebarGitStaged')
end)

r.run('directory summary distinguishes index-only changes from pending work', function()
  for _, case in ipairs({
    { 'D ', 'SidebarGitStaged' },
    { 'R ', 'SidebarGitStaged' },
    { 'C ', 'SidebarGitStaged' },
    { 'MM', 'SidebarGitDirty' },
    { 'AM', 'SidebarGitDirty' },
    { 'AD', 'SidebarGitDirty' },
  }) do
    local xy, expected = unpack(case)
    local stdout = xy .. ' pkg/file.txt\0'
    if xy:match('^[RC]') then stdout = stdout .. 'old.txt\0' end
    local map = files._build_git_status_map(stdout)
    r.assert_eq(map['pkg/'].hl, expected, xy)
    r.assert_eq(map['pkg/'].glyph, config.files.git_directory_glyphs.changed, xy)
  end
end)

r.run('all merge conflict types override other states throughout the directory tree', function()
  for _, xy in ipairs({ 'DD', 'AU', 'UD', 'UA', 'DU', 'AA', 'UU' }) do
    local map = files._build_git_status_map(table.concat({
      'A  pkg/staged.txt',
      '?? pkg/new.txt',
      ' M pkg/dirty.txt',
      xy .. ' pkg/nested/conflict.txt',
      '',
    }, '\0'))
    r.assert_eq(map['pkg/'].hl, 'SidebarGitConflict', xy)
    r.assert_eq(map['pkg/'].glyph, '!', xy)
    r.assert_eq(map['pkg/nested/'].glyph, '!', xy)
    r.assert_eq(map['pkg/nested/conflict.txt'].glyph, config.files.git_glyphs.unmerged, xy)
  end
end)

r.run('nested directories all receive the aggregated status', function()
  local map = files._build_git_status_map(' M a/b/c/file.txt\0')
  r.assert_eq(map['a/'].hl, 'SidebarGitDirty')
  r.assert_eq(map['a/b/'].hl, 'SidebarGitDirty')
  r.assert_eq(map['a/b/c/'].hl, 'SidebarGitDirty')
end)

r.run('empty stdout returns empty map', function()
  r.assert_eq(files._build_git_status_map(''), {})
  r.assert_eq(files._build_git_status_map(nil), {})
end)

-- ============================================================================
-- group: status code -> glyph mapping
-- ============================================================================

r.group('git status -> glyph')

r.run('!! ignored', function()
  local _, hl = files._git_status_to_glyph('!!')
  r.assert_eq(hl, 'SidebarGitIgnored')
end)

r.run('?? untracked', function()
  local _, hl = files._git_status_to_glyph('??')
  r.assert_eq(hl, 'SidebarGitNew')
end)

r.run('D in either column => deleted/dirty', function()
  local _, hl_x = files._git_status_to_glyph('D ')
  local _, hl_y = files._git_status_to_glyph(' D')
  r.assert_eq(hl_x, 'SidebarGitDirty')
  r.assert_eq(hl_y, 'SidebarGitDirty')
end)

r.run('R rename => dirty', function()
  local _, hl = files._git_status_to_glyph('R ')
  r.assert_eq(hl, 'SidebarGitDirty')
end)

r.run('A add => staged', function()
  local _, hl = files._git_status_to_glyph('A ')
  r.assert_eq(hl, 'SidebarGitStaged')
end)

r.run('MM staged-and-unstaged-modified => staged (X column wins)', function()
  local _, hl = files._git_status_to_glyph('MM')
  r.assert_eq(hl, 'SidebarGitStaged')
end)

r.run('" M" worktree-only modification => dirty', function()
  local _, hl = files._git_status_to_glyph(' M')
  r.assert_eq(hl, 'SidebarGitDirty')
end)

-- ============================================================================
-- group: render_tree engine
-- ============================================================================

r.group('render_tree')

local function file_node(name)
  return { name = name, type = 'file' }
end

local function dir_node(name, children, expanded)
  return {
    name = name,
    type = 'directory',
    children = children,
    expanded = expanded == nil and true or expanded,
  }
end

r.run('flat directory: collapsed dir hides its children, file rendered', function()
  local tree = {
    dir_node('pkg', { file_node('a.txt') }, false),
    file_node('top.txt'),
  }
  local lines, items = render.render_tree(tree, {})
  -- two visible lines: pkg (collapsed) and top.txt
  r.assert_eq(#lines, 2)
  r.assert_eq(items[1].type, 'dir')
  r.assert_eq(items[1].node.name, 'pkg')
  r.assert_eq(items[2].type, 'file')
  r.assert_eq(items[2].node.name, 'top.txt')
end)

r.run('expanded directory shows children with branch prefix', function()
  local tree = {
    dir_node('pkg', { file_node('a.txt'), file_node('b.txt') }, true),
  }
  local lines, items = render.render_tree(tree, {})
  r.assert_eq(#lines, 3)
  r.assert_eq(items[1].type, 'dir')
  r.assert_eq(items[2].node.name, 'a.txt')
  r.assert_eq(items[3].node.name, 'b.txt')
  -- last child uses └, non-last uses │
  if not lines[2]:find('│') then
    error('expected non-last child to use │ branch, got: ' .. lines[2])
  end
  if not lines[3]:find('└') then
    error('expected last child to use └ branch, got: ' .. lines[3])
  end
end)

r.run('filter hides dotfiles', function()
  local tree = {
    file_node('.hidden'),
    file_node('visible.txt'),
  }
  local lines, items = render.render_tree(tree, {
    filter = function(node) return not node.name:match('^%.') end,
  })
  r.assert_eq(#lines, 1)
  r.assert_eq(items[1].node.name, 'visible.txt')
end)

r.run('node_hl applies to the matched row only, not its subtree', function()
  local tree = {
    dir_node('.config', { dir_node('nvim', { file_node('init.lua') }, true) }, true),
  }
  local _, _, hls = render.render_tree(tree, {
    node_hl = function(node)
      if node.name:match('^%.') then return 'SidebarDotfile' end
    end,
  })
  local function groups_on(line)
    local out = {}
    for _, h in ipairs(hls) do
      if h.line == line and h.hl ~= 'SidebarIndent' then out[h.hl] = true end
    end
    return out
  end
  -- row 0 is .config itself, rows 1/2 are its descendants
  if not groups_on(0)['SidebarDotfile'] then
    error('expected .config row to carry SidebarDotfile')
  end
  if groups_on(1)['SidebarDotfile'] or groups_on(2)['SidebarDotfile'] then
    error('SidebarDotfile must not leak into the subtree')
  end
  if not groups_on(1)['SidebarFolderName'] then
    error('expected nvim row to keep its normal folder highlight')
  end
end)

r.run('node_context_hl is layered over descendants of a node_hl match', function()
  local tree = {
    dir_node('.config', { dir_node('nvim', { file_node('init.lua') }, true) }, true),
    file_node('plain.txt'),
  }
  local _, _, hls = render.render_tree(tree, {
    node_hl = function(node)
      if node.name:match('^%.') then return 'SidebarDotfile' end
    end,
    node_context_hl = 'SidebarDotfileDescendant',
  })
  local ctx = {}
  for _, h in ipairs(hls) do
    if h.hl == 'SidebarDotfileDescendant' then ctx[h.line] = true end
  end
  if ctx[0] then error('the dotfile row itself must not get the context highlight') end
  if not (ctx[1] and ctx[2]) then error('expected both descendant rows to get the context highlight') end
  if ctx[3] then error('rows outside the dotfile subtree must stay untouched') end
end)

r.run('compress_dirs collapses single-child expanded chain into one line', function()
  -- a/b/c with each containing exactly one expanded subdir, leaf has a file
  local leaf = dir_node('c', { file_node('x.txt') }, true)
  local b = dir_node('b', { leaf }, true)
  local a = dir_node('a', { b }, true)
  local lines = render.render_tree({ a }, { compress_dirs = true })
  -- expected: line 1 'a/b/c', line 2 'x.txt'  → 2 lines total
  r.assert_eq(#lines, 2)
  if not lines[1]:find('a/b/c') then
    error('expected compressed name "a/b/c", got: ' .. lines[1])
  end
end)

r.run('compress_dirs stops when a level has multiple visible children', function()
  local leaf = dir_node('c', { file_node('x.txt'), file_node('y.txt') }, true)
  local b = dir_node('b', { leaf }, true)
  local a = dir_node('a', { b }, true)
  local lines = render.render_tree({ a }, { compress_dirs = true })
  -- 'a/b/c' compressed, then x.txt and y.txt as children → 3 lines
  r.assert_eq(#lines, 3)
  if not lines[1]:find('a/b/c') then
    error('expected compressed name "a/b/c", got: ' .. lines[1])
  end
end)

r.run('file_suffix produces a virt_text entry', function()
  local tree = { file_node('a.txt') }
  local _, _, _, virt_texts = render.render_tree(tree, {
    file_suffix = function(_) return 'M', 'SidebarGitDirty' end,
  })
  r.assert_eq(#virt_texts, 1)
  r.assert_eq(virt_texts[1].line, 0)
  r.assert_eq(virt_texts[1].virt_text, { { 'M', 'SidebarGitDirty' } })
end)

r.run('Files collapses mixed statuses to one dot and expands to specific file icons', function()
  local state = require('lu5je0.ext.sidebar.state')
  local saved_map, saved_root = state.files.git_status_map, state.files.git_root
  local cwd = vim.fn.getcwd()
  state.files.git_root = cwd
  state.files.git_status_map = files._build_git_status_map(table.concat({
    ' D pkg/deleted.txt', '?? pkg/new.txt', 'A  pkg/staged.txt', '!! ignored/', '',
  }, '\0'))
  local children = {}
  for _, name in ipairs({ 'deleted.txt', 'new.txt', 'staged.txt' }) do
    local child = file_node(name)
    child.abs_path = cwd .. '/pkg/' .. name
    children[#children + 1] = child
  end
  local pkg = dir_node('pkg', children, false)
  pkg.abs_path = cwd .. '/pkg'
  local clean, ignored = dir_node('clean', {}, false), dir_node('ignored', {}, false)
  clean.abs_path, ignored.abs_path = cwd .. '/clean', cwd .. '/ignored'
  local opts = files._spec.render_opts(state.files, {})
  local _, _, _, collapsed = render.render_tree({ pkg, clean, ignored }, opts)
  pkg.expanded = true
  local _, _, _, expanded = render.render_tree({ pkg }, opts)
  state.files.git_status_map, state.files.git_root = saved_map, saved_root

  r.assert_eq(collapsed, {
    { line = 0, virt_text = { { '●', 'SidebarGitDirectoryDirty' } } },
    { line = 2, virt_text = { { config.files.git_glyphs.ignored, 'SidebarGitIgnored' } } },
  })
  r.assert_eq(expanded, {
    { line = 1, virt_text = { { config.files.git_glyphs.deleted, 'SidebarGitDirty' } } },
    { line = 2, virt_text = { { config.files.git_glyphs.untracked, 'SidebarGitNew' } } },
    { line = 3, virt_text = { { config.files.git_glyphs.staged, 'SidebarGitStaged' } } },
  })
end)

r.run('item_data fields are merged into items', function()
  local tree = { file_node('a.txt') }
  local _, items = render.render_tree(tree, {
    item_data = function(_) return { extra = 42 } end,
  })
  r.assert_eq(items[1].extra, 42)
end)

-- ============================================================================
-- group: live_filter (make_filter with state.files.live_filter)
-- ============================================================================

r.group('live_filter')

local state = require('lu5je0.ext.sidebar.state')
local tree_mod = require('lu5je0.ext.sidebar.sources.files.tree')

r.run('live_filter hides non-matching files', function()
  state.files.live_filter = 'lua'
  state.files.hide_dotfiles = false
  local filter = tree_mod.make_filter(nil)
  r.assert_eq(filter(file_node('init.lua')), true)
  r.assert_eq(filter(file_node('readme.md')), false)
  state.files.live_filter = nil
end)

r.run('live_filter directories are never filtered', function()
  state.files.live_filter = 'lua'
  state.files.hide_dotfiles = false
  local filter = tree_mod.make_filter(nil)
  local dir = dir_node('src', { file_node('readme.md') }, true)
  r.assert_eq(filter(dir), true)
  state.files.live_filter = nil
end)

r.run('live_filter is case-insensitive', function()
  state.files.live_filter = 'LUA'
  state.files.hide_dotfiles = false
  local filter = tree_mod.make_filter(nil)
  r.assert_eq(filter(file_node('init.lua')), true)
  r.assert_eq(filter(file_node('Init.LUA')), true)
  state.files.live_filter = nil
end)

r.run('live_filter supports regex patterns', function()
  state.files.live_filter = '\\.lua$'
  state.files.hide_dotfiles = false
  local filter = tree_mod.make_filter(nil)
  r.assert_eq(filter(file_node('init.lua')), true)
  r.assert_eq(filter(file_node('lua_stuff.txt')), false)
  state.files.live_filter = nil
end)

r.run('live_filter supports Perl-style lazy quantifiers', function()
  state.files.live_filter = 'i.*?t'
  state.files.hide_dotfiles = false
  local filter = tree_mod.make_filter(nil)
  r.assert_eq(filter(file_node('init.lua')), true)
  r.assert_eq(filter(file_node('test.txt')), false)
  state.files.live_filter = nil
end)

r.run('live_filter invalid regex does not crash', function()
  state.files.live_filter = '[invalid'
  state.files.hide_dotfiles = false
  local filter = tree_mod.make_filter(nil)
  -- invalid regex means regex is nil, nothing is filtered
  r.assert_eq(filter(file_node('anything.txt')), true)
  state.files.live_filter = nil
end)

r.run('live_filter empty string does not filter', function()
  state.files.live_filter = ''
  state.files.hide_dotfiles = false
  local filter = tree_mod.make_filter(nil)
  r.assert_eq(filter(file_node('anything.txt')), true)
  state.files.live_filter = nil
end)

r.run('live_filter combined with dotfile hiding', function()
  state.files.live_filter = 'rc'
  state.files.hide_dotfiles = true
  local filter = tree_mod.make_filter(nil)
  r.assert_eq(filter({ name = '.bashrc', type = 'file', abs_path = '/home/.bashrc' }), false)
  r.assert_eq(filter({ name = 'vimrc', type = 'file', abs_path = '/home/vimrc' }), true)
  r.assert_eq(filter({ name = 'readme.md', type = 'file', abs_path = '/home/readme.md' }), false)
  state.files.live_filter = nil
end)

-- ============================================================================
-- group: reveal anchor
-- ============================================================================

r.group('reveal anchor')

r.run('anchor_dir on a directory target anchors on the directory itself', function()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  r.assert_eq(files.anchor_dir(dir), dir)
  vim.fn.delete(dir, 'rf')
end)

r.run('anchor_dir on a file target anchors on its parent', function()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, 'p')
  local f = dir .. '/a.txt'
  vim.fn.writefile({ 'x' }, f)
  r.assert_eq(files.anchor_dir(f), dir)
  vim.fn.delete(dir, 'rf')
end)

r.run('tree name truncation reserves suffix space and keeps full node names', function()
  local render = require('lu5je0.ext.sidebar.render')
  local name = '很长的提交标题以及后续内容'
  local node = { name = name, type = 'directory', children = {}, expanded = false }
  local lines, items, _, suffix = render.render_tree({ node }, {
    name_width = 24, flat_depth = 1,
    get_dir_icon = function() return '>' end,
    dir_suffix = function() return '10-29', 'Comment' end,
  })
  r.assert_truthy(lines[1]:find('…',1,true))
  r.assert_truthy(vim.fn.strdisplaywidth(lines[1]) + 6 <= 24)
  r.assert_eq(items[1].node.name, name)
  r.assert_eq(suffix[1].virt_text[1][1], '10-29')
end)

-- ============================================================================
-- summary
-- ============================================================================

r.finish()
