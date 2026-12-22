-- fs-edit end-to-end tests: real tempdir + real buffer + direct action execution.
-- Verifies disk state after operations.
-- Usage: cd vim && nvim --headless -u NONE -l tests/ext/sidebar/fs_edit_e2e_spec.lua

local repo_root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h:h:h')
vim.opt.runtimepath:prepend(repo_root .. '/vim')

local h = dofile(vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h') .. '/helpers.lua')
local r = h.make_runner()

local fs_edit = require('lu5je0.ext.sidebar.sources.files.fs-edit')
local actions_mod = require('lu5je0.ext.sidebar.sources.files.fs-edit.actions')
local model_mod = require('lu5je0.ext.sidebar.sources.files.fs-edit.model')
local guard = require('lu5je0.ext.sidebar.sources.files.fs-edit.guard')
local parse_line = actions_mod.parse_line

-- ============================================================================
-- Helpers
-- ============================================================================

local function mkdir(path) vim.fn.mkdir(path, 'p') end
local function writefile(path, content) vim.fn.writefile(content or {''}, path) end
local function exists(path) return vim.uv.fs_stat(path) ~= nil end
local function isdir(path) local s = vim.uv.fs_stat(path); return s and s.type == 'directory' end
local function isfile(path) local s = vim.uv.fs_stat(path); return s and s.type == 'file' end
local function readfile(path) return table.concat(vim.fn.readfile(path), '\n') end

local function make_fixture()
  local tmp = vim.fn.tempname()
  mkdir(tmp)
  mkdir(tmp .. '/src')
  writefile(tmp .. '/src/a.txt', {'aaa'})
  writefile(tmp .. '/src/b.txt', {'bbb'})
  writefile(tmp .. '/top.txt', {'top'})
  return tmp
end

local function gsub(s, pat, rep) return (s:gsub(pat, rep)) end

-- Open fs-edit, return buf and execute helper.
-- The execute helper bypasses confirm UI: computes actions and runs them directly.
local function open_and_helpers(dir_path)
  fs_edit.open_dir(dir_path, { inplace = true })
  local buf = vim.api.nvim_get_current_buf()
  -- the session table IS the model (extended with buf/win)
  local session = fs_edit._sessions[buf]

  local function do_save()
    local all_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    model_mod.reconcile(session, all_lines)
    local dupes = model_mod.check_dupes(session)
    if #dupes > 0 then
      error('do_save: duplicates detected: ' .. table.concat(dupes, ', '), 2)
    end
    local actions = model_mod.diff(session)
    if #actions == 0 then return end
    actions_mod.add_implicit_creates(actions, session.root_dir)
    actions_mod.execute_actions(actions, function(ordered) return guard.check(session, ordered) end)
    model_mod.rebuild(session, {})
  end

  -- Exercise tree.enter through the buffer-local mapping.
  local function do_enter(line_nr)
    vim.api.nvim_win_set_cursor(0, { line_nr, 0 })
    local maps = vim.api.nvim_buf_get_keymap(buf, 'n')
    for _, m in ipairs(maps) do
      if m.lhs == '<CR>' then
        if m.callback then
          m.callback()
        end
        return
      end
    end
  end

  return buf, session, do_save, do_enter
end

local function find_line(buf, pattern, after)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  for i = (after or 1), #lines do
    if lines[i]:find(pattern, 1, true) then return i end
  end
  return nil
end

local function buf_lines(buf)
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

-- ============================================================================
r.group('e2e: rename dir + expand + rename child + save')
-- ============================================================================

r.run('disk reflects both renames', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Rename src/ → dst/
  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line, 'src/ not found')
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, src_line - 1, src_line, false,
    { gsub(lines[src_line], 'src/', 'dst/') })

  -- Expand dst/
  do_enter(src_line)

  -- Rename a.txt → a2.txt
  local a_line = find_line(buf, 'a.txt', src_line + 1)
  r.assert_truthy(a_line, 'a.txt not found')
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, a_line - 1, a_line, false,
    { gsub(lines[a_line], 'a%.txt', 'a2.txt') })

  do_save()

  r.assert_truthy(isdir(tmp .. '/dst'), 'dst/ should exist')
  r.assert_truthy(not exists(tmp .. '/src'), 'src/ should not exist')
  r.assert_truthy(isfile(tmp .. '/dst/a2.txt'), 'dst/a2.txt should exist')
  r.assert_truthy(isfile(tmp .. '/dst/b.txt'), 'dst/b.txt should exist')
  r.assert_eq(readfile(tmp .. '/dst/a2.txt'), 'aaa')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: copy dir + expand + rename child + save')
-- ============================================================================

r.run('original preserved, copy has renamed child', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Duplicate src/ line and rename copy to dst/
  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  local lines = buf_lines(buf)
  local src_text = lines[src_line]
  vim.api.nvim_buf_set_lines(buf, src_line, src_line, false, { src_text })
  local copy_line = src_line + 1
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, copy_line - 1, copy_line, false,
    { gsub(lines[copy_line], 'src/', 'dst/') })

  -- Expand dst/ (triggers phantom re-id + phantom children)
  do_enter(copy_line)

  -- Rename a.txt → a2.txt inside dst/
  local a_line = find_line(buf, 'a.txt', copy_line + 1)
  r.assert_truthy(a_line, 'a.txt not found')
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, a_line - 1, a_line, false,
    { gsub(lines[a_line], 'a%.txt', 'a2.txt') })

  do_save()

  r.assert_truthy(isdir(tmp .. '/src'), 'src/ preserved')
  r.assert_truthy(isfile(tmp .. '/src/a.txt'), 'src/a.txt preserved')
  r.assert_truthy(isdir(tmp .. '/dst'), 'dst/ should exist')
  r.assert_truthy(isfile(tmp .. '/dst/a2.txt'), 'dst/a2.txt should exist')
  r.assert_truthy(isfile(tmp .. '/dst/b.txt'), 'dst/b.txt should exist')
  r.assert_eq(readfile(tmp .. '/dst/a2.txt'), 'aaa')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: copy dir + expand + delete all children + save')
-- ============================================================================

r.run('only empty dir created', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, src_line, src_line, false, { lines[src_line] })
  local copy_line = src_line + 1
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, copy_line - 1, copy_line, false,
    { gsub(lines[copy_line], 'src/', 'empty/') })

  -- Expand
  do_enter(copy_line)

  -- Delete all children
  lines = buf_lines(buf)
  local _, _, parent_depth = parse_line(lines[copy_line])
  local del_end = copy_line
  for i = copy_line + 1, #lines do
    local _, _, d = parse_line(lines[i])
    if d <= parent_depth then break end
    del_end = i
  end
  if del_end > copy_line then
    vim.api.nvim_buf_set_lines(buf, copy_line, del_end, false, {})
  end

  do_save()

  r.assert_truthy(isdir(tmp .. '/empty'), 'empty/ should exist')
  local handle = vim.uv.fs_scandir(tmp .. '/empty')
  local first = handle and vim.uv.fs_scandir_next(handle)
  r.assert_eq(first, nil)
  r.assert_truthy(isfile(tmp .. '/src/a.txt'), 'src/a.txt intact')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: copy dir unexpanded + save = bulk copy')
-- ============================================================================

r.run('bulk copy works', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, src_line, src_line, false, { lines[src_line] })
  local copy_line = src_line + 1
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, copy_line - 1, copy_line, false,
    { gsub(lines[copy_line], 'src/', 'dup/') })

  do_save()

  r.assert_truthy(isdir(tmp .. '/dup'), 'dup/ should exist')
  r.assert_truthy(isfile(tmp .. '/dup/a.txt'))
  r.assert_truthy(isfile(tmp .. '/dup/b.txt'))
  r.assert_eq(readfile(tmp .. '/dup/a.txt'), 'aaa')
  r.assert_truthy(isdir(tmp .. '/src'), 'src/ preserved')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: multi-relocate (yy+p twice, rename both, delete original)')
-- ============================================================================

r.run('two copies created, original gone', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  local top_line = find_line(buf, 'top.txt')
  r.assert_truthy(top_line)
  local lines = buf_lines(buf)
  local top_text = lines[top_line]
  -- Paste two copies below
  vim.api.nvim_buf_set_lines(buf, top_line, top_line, false, { top_text, top_text })
  -- Rename copies
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, top_line, top_line + 2, false, {
    gsub(lines[top_line + 1], 'top%.txt', 't1.txt'),
    gsub(lines[top_line + 2], 'top%.txt', 't2.txt'),
  })
  -- Delete original
  vim.api.nvim_buf_set_lines(buf, top_line - 1, top_line, false, {})

  do_save()

  r.assert_truthy(not exists(tmp .. '/top.txt'), 'top.txt gone')
  r.assert_truthy(isfile(tmp .. '/t1.txt'), 't1.txt exists')
  r.assert_truthy(isfile(tmp .. '/t2.txt'), 't2.txt exists')
  r.assert_eq(readfile(tmp .. '/t1.txt'), 'top')
  r.assert_eq(readfile(tmp .. '/t2.txt'), 'top')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: path swap')
-- ============================================================================

r.run('A and B swapped on disk', function()
  local tmp = make_fixture()
  writefile(tmp .. '/x.txt', {'XX'})
  writefile(tmp .. '/y.txt', {'YY'})
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Find x.txt and y.txt by ID
  local lines = buf_lines(buf)
  local x_line, y_line
  for i, l in ipairs(lines) do
    local _, name = parse_line(l)
    if name == 'x.txt' then x_line = i end
    if name == 'y.txt' then y_line = i end
  end
  r.assert_truthy(x_line, 'x.txt not found')
  r.assert_truthy(y_line, 'y.txt not found')

  -- Swap names in buffer
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, x_line - 1, x_line, false,
    { gsub(lines[x_line], 'x%.txt', 'y.txt') })
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, y_line - 1, y_line, false,
    { gsub(lines[y_line], 'y%.txt', 'x.txt') })

  do_save()

  r.assert_eq(readfile(tmp .. '/x.txt'), 'YY')
  r.assert_eq(readfile(tmp .. '/y.txt'), 'XX')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: copy of copy (chain)')
-- ============================================================================

r.run('chain copy produces correct disk layout', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Copy src/ → dst/
  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, src_line, src_line, false, { lines[src_line] })
  local dst_line = src_line + 1
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, dst_line - 1, dst_line, false,
    { gsub(lines[dst_line], 'src/', 'dst/') })

  -- Expand dst/
  do_enter(dst_line)

  -- Inside dst/, duplicate the dst/ dir line (same id as dst/) to get dst/sub/
  -- Actually we need to copy one of the phantom children as a dir... simpler:
  -- Just save dst/ with children as-is, verify bulk works, then trust chain
  -- For true chain: copy dst/ line again below src/
  lines = buf_lines(buf)
  -- Find dst/ line (it's at dst_line still)
  local dst_text = lines[dst_line]
  -- Insert copy after all dst children
  local _, _, dst_depth = parse_line(dst_text)
  local insert_after = dst_line
  for i = dst_line + 1, #lines do
    local _, _, d = parse_line(lines[i])
    if d <= dst_depth then break end
    insert_after = i
  end
  vim.api.nvim_buf_set_lines(buf, insert_after, insert_after, false, { dst_text })
  local chain_line = insert_after + 1
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, chain_line - 1, chain_line, false,
    { gsub(lines[chain_line], 'dst/', 'chain/') })

  -- Expand chain/ (triggers re-id since dst/ id appears multiple times)
  do_enter(chain_line)

  do_save()

  r.assert_truthy(isdir(tmp .. '/src'), 'src/ preserved')
  r.assert_truthy(isdir(tmp .. '/dst'), 'dst/ exists')
  r.assert_truthy(isfile(tmp .. '/dst/a.txt'))
  r.assert_truthy(isdir(tmp .. '/chain'), 'chain/ exists')
  r.assert_truthy(isfile(tmp .. '/chain/a.txt'))
  r.assert_truthy(isfile(tmp .. '/chain/b.txt'))

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: self-reference paste inside dir')
-- ============================================================================

r.run('expanding self-ref copy does not contain itself', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Expand src/
  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  do_enter(src_line)

  -- Paste src/ inside itself (insert src/ line as child of src/)
  local lines = buf_lines(buf)
  local src_text = lines[src_line]
  -- Find end of src/ children
  local _, _, src_depth = parse_line(src_text)
  local last_child = src_line
  for i = src_line + 1, #lines do
    local _, _, d = parse_line(lines[i])
    if d <= src_depth then break end
    last_child = i
  end
  -- Insert self-reference as child (same id, indented)
  local child_indent = string.rep('  ', src_depth + 1)
  local self_ref = src_text:gsub('^%s*', child_indent)
  vim.api.nvim_buf_set_lines(buf, last_child, last_child, false, { self_ref })

  -- Expand the self-reference
  local self_line = last_child + 1
  do_enter(self_line)

  -- Check: the expanded self-reference should NOT contain another src/
  lines = buf_lines(buf)
  local _, _, self_depth = parse_line(lines[self_line])
  local found_recursive = false
  for i = self_line + 1, #lines do
    local _, name, d, is_dir = parse_line(lines[i])
    if d <= self_depth then break end
    if is_dir and name == 'src/' then
      found_recursive = true
      break
    end
  end
  r.assert_truthy(not found_recursive, 'no recursive src/ inside self-reference')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: rename dir + expand + mixed child edits + save')
-- ============================================================================

r.run('rename child + delete another child', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Expand src/
  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  do_enter(src_line)

  -- Rename a.txt → a2.txt
  local a_line = find_line(buf, 'a.txt', src_line + 1)
  r.assert_truthy(a_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, a_line - 1, a_line, false,
    { gsub(lines[a_line], 'a%.txt', 'a2.txt') })

  -- Delete b.txt
  local b_line = find_line(buf, 'b.txt', src_line + 1)
  r.assert_truthy(b_line)
  vim.api.nvim_buf_set_lines(buf, b_line - 1, b_line, false, {})

  do_save()

  r.assert_truthy(isdir(tmp .. '/src'), 'src/ exists')
  r.assert_truthy(isfile(tmp .. '/src/a2.txt'), 'a2.txt exists')
  r.assert_truthy(not exists(tmp .. '/src/a.txt'), 'a.txt gone')
  r.assert_truthy(not exists(tmp .. '/src/b.txt'), 'b.txt gone')
  r.assert_eq(readfile(tmp .. '/src/a2.txt'), 'aaa')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: copy dir + expand + collapse (with edits) + save')
-- ============================================================================

r.run('edits inside collapsed copy still apply on save', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Copy src/ → dst/
  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, src_line, src_line, false, { lines[src_line] })
  local copy_line = src_line + 1
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, copy_line - 1, copy_line, false,
    { gsub(lines[copy_line], 'src/', 'dst/') })

  -- Expand dst/
  do_enter(copy_line)

  -- Rename a.txt → renamed.txt
  local a_line = find_line(buf, 'a.txt', copy_line + 1)
  r.assert_truthy(a_line)
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, a_line - 1, a_line, false,
    { gsub(lines[a_line], 'a%.txt', 'renamed.txt') })

  -- Collapse dst/
  do_enter(copy_line)

  -- Save (collapsed state; edits should be in saved_children)
  do_save()

  r.assert_truthy(isdir(tmp .. '/dst'), 'dst/ exists')
  r.assert_truthy(isfile(tmp .. '/dst/renamed.txt'), 'renamed.txt exists')
  r.assert_truthy(isfile(tmp .. '/dst/b.txt'), 'b.txt exists')
  r.assert_eq(readfile(tmp .. '/dst/renamed.txt'), 'aaa')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: copy dir + expand + no edits + save = bulk copy')
-- ============================================================================

r.run('expanded but unmodified phantom = bulk copy', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, src_line, src_line, false, { lines[src_line] })
  local copy_line = src_line + 1
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, copy_line - 1, copy_line, false,
    { gsub(lines[copy_line], 'src/', 'dup2/') })

  -- Expand dup2/ but don't change anything
  do_enter(copy_line)

  do_save()

  r.assert_truthy(isdir(tmp .. '/dup2'), 'dup2/ exists')
  r.assert_truthy(isfile(tmp .. '/dup2/a.txt'))
  r.assert_truthy(isfile(tmp .. '/dup2/b.txt'))
  r.assert_eq(readfile(tmp .. '/dup2/a.txt'), 'aaa')
  r.assert_eq(readfile(tmp .. '/dup2/b.txt'), 'bbb')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: simple rename dir (no expand)')
-- ============================================================================

r.run('dir renamed on disk without expand', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, src_line - 1, src_line, false,
    { gsub(lines[src_line], 'src/', 'renamed_dir/') })

  do_save()

  r.assert_truthy(isdir(tmp .. '/renamed_dir'), 'renamed_dir/ exists')
  r.assert_truthy(not exists(tmp .. '/src'), 'src/ gone')
  r.assert_truthy(isfile(tmp .. '/renamed_dir/a.txt'), 'contents preserved')
  r.assert_truthy(isfile(tmp .. '/renamed_dir/b.txt'))

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: create new file + new dir')
-- ============================================================================

r.run('new file and dir created on disk', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Add new lines at end of buffer
  local lines = buf_lines(buf)
  local count = #lines
  vim.api.nvim_buf_set_lines(buf, count, count, false, { 'newfile.txt', 'newdir/' })

  do_save()

  r.assert_truthy(isfile(tmp .. '/newfile.txt'), 'newfile.txt created')
  r.assert_truthy(isdir(tmp .. '/newdir'), 'newdir/ created')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: move file into dir')
-- ============================================================================

r.run('file moved inside expanded dir on disk', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Expand src/
  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  do_enter(src_line)

  -- Find top.txt and move it into src/ (indent it as child of src/)
  local top_line = find_line(buf, 'top.txt')
  r.assert_truthy(top_line)
  local lines = buf_lines(buf)
  local top_text = lines[top_line]
  -- Remove from current position
  vim.api.nvim_buf_set_lines(buf, top_line - 1, top_line, false, {})
  -- Insert as child of src/ (after src/ line with one level indent)
  local _, _, src_depth = parse_line(buf_lines(buf)[src_line])
  local child_indent = string.rep('  ', src_depth + 1)
  -- Extract just the id+name part
  local id_part = top_text:match('^%s*(.*)')
  vim.api.nvim_buf_set_lines(buf, src_line, src_line, false, { child_indent .. id_part })

  do_save()

  r.assert_truthy(not exists(tmp .. '/top.txt'), 'top.txt gone from root')
  r.assert_truthy(isfile(tmp .. '/src/top.txt'), 'top.txt inside src/')
  r.assert_eq(readfile(tmp .. '/src/top.txt'), 'top')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: copy dir + expand + rename child + delete same child from source')
-- ============================================================================

r.run('copy reads before source delete runs', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Expand src/ first
  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  do_enter(src_line)

  -- Copy src/ → dst/ (insert after src/ and its children)
  local lines = buf_lines(buf)
  local _, _, src_depth = parse_line(lines[src_line])
  local insert_after = src_line
  for i = src_line + 1, #lines do
    local _, _, d = parse_line(lines[i])
    if d <= src_depth then break end
    insert_after = i
  end
  vim.api.nvim_buf_set_lines(buf, insert_after, insert_after, false, { lines[src_line] })
  local copy_line = insert_after + 1
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, copy_line - 1, copy_line, false,
    { gsub(lines[copy_line], 'src/', 'dst/') })

  -- Expand dst/
  do_enter(copy_line)

  -- Rename a.txt inside dst/ to a_copy.txt
  local dst_a_line
  lines = buf_lines(buf)
  for i = copy_line + 1, #lines do
    if lines[i]:find('a.txt', 1, true) then
      dst_a_line = i
      break
    end
  end
  r.assert_truthy(dst_a_line)
  vim.api.nvim_buf_set_lines(buf, dst_a_line - 1, dst_a_line, false,
    { gsub(lines[dst_a_line], 'a%.txt', 'a_copy.txt') })

  -- Delete a.txt from src/ (the original)
  local src_a_line = find_line(buf, 'a.txt', src_line + 1)
  r.assert_truthy(src_a_line)
  vim.api.nvim_buf_set_lines(buf, src_a_line - 1, src_a_line, false, {})

  do_save()

  -- src/ should no longer have a.txt
  r.assert_truthy(not exists(tmp .. '/src/a.txt'), 'src/a.txt deleted')
  r.assert_truthy(isfile(tmp .. '/src/b.txt'), 'src/b.txt preserved')
  -- dst/ should have a_copy.txt (copied from a.txt before it was deleted)
  r.assert_truthy(isdir(tmp .. '/dst'), 'dst/ exists')
  r.assert_truthy(isfile(tmp .. '/dst/a_copy.txt'), 'dst/a_copy.txt exists')
  r.assert_eq(readfile(tmp .. '/dst/a_copy.txt'), 'aaa')
  r.assert_truthy(isfile(tmp .. '/dst/b.txt'), 'dst/b.txt exists')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: simple file rename')
-- ============================================================================

r.run('file renamed on disk', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  local top_line = find_line(buf, 'top.txt')
  r.assert_truthy(top_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, top_line - 1, top_line, false,
    { gsub(lines[top_line], 'top%.txt', 'bottom.txt') })

  do_save()

  r.assert_truthy(not exists(tmp .. '/top.txt'), 'top.txt gone')
  r.assert_truthy(isfile(tmp .. '/bottom.txt'), 'bottom.txt exists')
  r.assert_eq(readfile(tmp .. '/bottom.txt'), 'top')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: delete file')
-- ============================================================================

r.run('file removed from disk', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  local top_line = find_line(buf, 'top.txt')
  r.assert_truthy(top_line)
  vim.api.nvim_buf_set_lines(buf, top_line - 1, top_line, false, {})

  do_save()

  r.assert_truthy(not exists(tmp .. '/top.txt'), 'top.txt deleted')
  r.assert_truthy(isdir(tmp .. '/src'), 'src/ still there')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: copy file (yy+p+rename)')
-- ============================================================================

r.run('file duplicated on disk', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  local top_line = find_line(buf, 'top.txt')
  r.assert_truthy(top_line)
  local lines = buf_lines(buf)
  -- Duplicate and rename copy
  vim.api.nvim_buf_set_lines(buf, top_line, top_line, false,
    { gsub(lines[top_line], 'top%.txt', 'top_copy.txt') })

  do_save()

  r.assert_truthy(isfile(tmp .. '/top.txt'), 'original preserved')
  r.assert_truthy(isfile(tmp .. '/top_copy.txt'), 'copy created')
  r.assert_eq(readfile(tmp .. '/top_copy.txt'), 'top')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: move file out of dir')
-- ============================================================================

r.run('file moved from subdir to root', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Expand src/
  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  do_enter(src_line)

  -- Find a.txt inside src/ and move it to root level (remove indent)
  local a_line = find_line(buf, 'a.txt', src_line + 1)
  r.assert_truthy(a_line)
  local lines = buf_lines(buf)
  local a_text = lines[a_line]
  -- Remove from current position
  vim.api.nvim_buf_set_lines(buf, a_line - 1, a_line, false, {})
  -- Insert at end of buffer at root depth (no indent, keep id)
  local id_part = a_text:match('^%s*(.*)')
  local total = vim.api.nvim_buf_line_count(buf)
  vim.api.nvim_buf_set_lines(buf, total, total, false, { id_part })

  do_save()

  r.assert_truthy(isfile(tmp .. '/a.txt'), 'a.txt at root')
  r.assert_truthy(not exists(tmp .. '/src/a.txt'), 'a.txt gone from src/')
  r.assert_eq(readfile(tmp .. '/a.txt'), 'aaa')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: create nested path')
-- ============================================================================

r.run('intermediate dirs auto-created', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Add a new line with nested path
  local total = vim.api.nvim_buf_line_count(buf)
  vim.api.nvim_buf_set_lines(buf, total, total, false, { 'deep/nested/file.txt' })

  do_save()

  r.assert_truthy(isdir(tmp .. '/deep'), 'deep/ created')
  r.assert_truthy(isdir(tmp .. '/deep/nested'), 'deep/nested/ created')
  r.assert_truthy(isfile(tmp .. '/deep/nested/file.txt'), 'file.txt created')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: rename dir + add new file inside')
-- ============================================================================

r.run('dir renamed and new file created inside', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Rename src/ → lib/
  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, src_line - 1, src_line, false,
    { gsub(lines[src_line], 'src/', 'lib/') })

  -- Expand lib/
  do_enter(src_line)

  -- Add new file inside lib/
  lines = buf_lines(buf)
  local _, _, src_depth = parse_line(lines[src_line])
  local child_indent = string.rep('  ', src_depth + 1)
  -- Insert after last child
  local insert_pos = src_line
  for i = src_line + 1, #lines do
    local _, _, d = parse_line(lines[i])
    if d <= src_depth then break end
    insert_pos = i
  end
  vim.api.nvim_buf_set_lines(buf, insert_pos, insert_pos, false,
    { child_indent .. 'new.lua' })

  do_save()

  r.assert_truthy(isdir(tmp .. '/lib'), 'lib/ exists')
  r.assert_truthy(not exists(tmp .. '/src'), 'src/ gone')
  r.assert_truthy(isfile(tmp .. '/lib/a.txt'), 'a.txt preserved')
  r.assert_truthy(isfile(tmp .. '/lib/new.lua'), 'new.lua created')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: copy dir + expand + add new file inside')
-- ============================================================================

r.run('copy with new file added', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Copy src/ → dst/
  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, src_line, src_line, false, { lines[src_line] })
  local copy_line = src_line + 1
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, copy_line - 1, copy_line, false,
    { gsub(lines[copy_line], 'src/', 'dst/') })

  -- Expand dst/
  do_enter(copy_line)

  -- Add new file inside dst/
  lines = buf_lines(buf)
  local _, _, copy_depth = parse_line(lines[copy_line])
  local child_indent = string.rep('  ', copy_depth + 1)
  local insert_pos = copy_line
  for i = copy_line + 1, #lines do
    local _, _, d = parse_line(lines[i])
    if d <= copy_depth then break end
    insert_pos = i
  end
  vim.api.nvim_buf_set_lines(buf, insert_pos, insert_pos, false,
    { child_indent .. 'extra.txt' })

  do_save()

  r.assert_truthy(isdir(tmp .. '/dst'), 'dst/ exists')
  r.assert_truthy(isfile(tmp .. '/dst/a.txt'), 'a.txt copied')
  r.assert_truthy(isfile(tmp .. '/dst/b.txt'), 'b.txt copied')
  r.assert_truthy(isfile(tmp .. '/dst/extra.txt'), 'extra.txt created')
  r.assert_truthy(isdir(tmp .. '/src'), 'src/ preserved')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: multiple dirs renamed simultaneously')
-- ============================================================================

r.run('all dirs renamed on disk', function()
  local tmp = vim.fn.tempname()
  mkdir(tmp)
  mkdir(tmp .. '/alpha')
  mkdir(tmp .. '/beta')
  mkdir(tmp .. '/gamma')
  writefile(tmp .. '/alpha/x.txt', {'ax'})
  writefile(tmp .. '/beta/y.txt', {'by'})
  writefile(tmp .. '/gamma/z.txt', {'gz'})

  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Rename all three
  local lines = buf_lines(buf)
  for i, l in ipairs(lines) do
    local _, name = parse_line(l)
    if name == 'alpha/' then
      vim.api.nvim_buf_set_lines(buf, i - 1, i, false, { gsub(l, 'alpha/', 'aaa/') })
    elseif name == 'beta/' then
      vim.api.nvim_buf_set_lines(buf, i - 1, i, false, { gsub(l, 'beta/', 'bbb/') })
    elseif name == 'gamma/' then
      vim.api.nvim_buf_set_lines(buf, i - 1, i, false, { gsub(l, 'gamma/', 'ccc/') })
    end
  end

  do_save()

  r.assert_truthy(isdir(tmp .. '/aaa'), 'aaa/ exists')
  r.assert_truthy(isdir(tmp .. '/bbb'), 'bbb/ exists')
  r.assert_truthy(isdir(tmp .. '/ccc'), 'ccc/ exists')
  r.assert_truthy(not exists(tmp .. '/alpha'))
  r.assert_truthy(not exists(tmp .. '/beta'))
  r.assert_truthy(not exists(tmp .. '/gamma'))
  r.assert_eq(readfile(tmp .. '/aaa/x.txt'), 'ax')
  r.assert_eq(readfile(tmp .. '/bbb/y.txt'), 'by')
  r.assert_eq(readfile(tmp .. '/ccc/z.txt'), 'gz')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: copy dir + expand + rename child + rename parent')
-- ============================================================================

r.run('both parent and child renames applied', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Copy src/ → dst/
  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, src_line, src_line, false, { lines[src_line] })
  local copy_line = src_line + 1
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, copy_line - 1, copy_line, false,
    { gsub(lines[copy_line], 'src/', 'dst/') })

  -- Expand dst/
  do_enter(copy_line)

  -- Rename a.txt → aa.txt inside dst/
  local a_line = find_line(buf, 'a.txt', copy_line + 1)
  r.assert_truthy(a_line)
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, a_line - 1, a_line, false,
    { gsub(lines[a_line], 'a%.txt', 'aa.txt') })

  -- Now also rename dst/ → final/
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, copy_line - 1, copy_line, false,
    { gsub(lines[copy_line], 'dst/', 'final/') })

  do_save()

  r.assert_truthy(isdir(tmp .. '/final'), 'final/ exists')
  r.assert_truthy(isfile(tmp .. '/final/aa.txt'), 'aa.txt inside final/')
  r.assert_truthy(isfile(tmp .. '/final/b.txt'), 'b.txt inside final/')
  r.assert_eq(readfile(tmp .. '/final/aa.txt'), 'aaa')
  r.assert_truthy(isdir(tmp .. '/src'), 'src/ preserved')
  r.assert_truthy(not exists(tmp .. '/dst'), 'dst/ should not exist')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: rename dir + move child to another dir')
-- ============================================================================

r.run('child moved across directories', function()
  local tmp = vim.fn.tempname()
  mkdir(tmp)
  mkdir(tmp .. '/foo')
  mkdir(tmp .. '/bar')
  writefile(tmp .. '/foo/x.txt', {'xx'})
  writefile(tmp .. '/bar/y.txt', {'yy'})

  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Expand both foo/ and bar/
  local foo_line = find_line(buf, 'foo/')
  r.assert_truthy(foo_line)
  do_enter(foo_line)

  local bar_line = find_line(buf, 'bar/')
  r.assert_truthy(bar_line)
  do_enter(bar_line)

  -- Move x.txt from foo/ into bar/ (change indent)
  local x_line = find_line(buf, 'x.txt', foo_line + 1)
  r.assert_truthy(x_line)
  local lines = buf_lines(buf)
  local x_text = lines[x_line]
  -- Remove from foo/
  vim.api.nvim_buf_set_lines(buf, x_line - 1, x_line, false, {})
  -- Find bar/'s children end and insert there
  bar_line = find_line(buf, 'bar/')
  r.assert_truthy(bar_line)
  lines = buf_lines(buf)
  local _, _, bar_depth = parse_line(lines[bar_line])
  local bar_end = bar_line
  for i = bar_line + 1, #lines do
    local _, _, d = parse_line(lines[i])
    if d <= bar_depth then break end
    bar_end = i
  end
  local bar_indent = string.rep('  ', bar_depth + 1)
  local id_part = x_text:match('^%s*(.*)')
  vim.api.nvim_buf_set_lines(buf, bar_end, bar_end, false, { bar_indent .. id_part })

  do_save()

  r.assert_truthy(not exists(tmp .. '/foo/x.txt'), 'x.txt gone from foo/')
  r.assert_truthy(isfile(tmp .. '/bar/x.txt'), 'x.txt in bar/')
  r.assert_eq(readfile(tmp .. '/bar/x.txt'), 'xx')
  r.assert_truthy(isfile(tmp .. '/bar/y.txt'), 'y.txt preserved')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: same source copied twice with different child edits')
-- ============================================================================

r.run('two copies from same source, independently edited', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  local lines = buf_lines(buf)
  local src_text = lines[src_line]

  -- Copy src/ → copy1/
  vim.api.nvim_buf_set_lines(buf, src_line, src_line, false, { src_text })
  local c1_line = src_line + 1
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, c1_line - 1, c1_line, false,
    { gsub(lines[c1_line], 'src/', 'copy1/') })

  -- Copy src/ → copy2/ (insert after copy1/)
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, c1_line, c1_line, false, { lines[src_line] })
  local c2_line = c1_line + 1
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, c2_line - 1, c2_line, false,
    { gsub(lines[c2_line], 'src/', 'copy2/') })

  -- Expand copy1/
  do_enter(c1_line)
  -- Rename a.txt → one.txt in copy1/
  local a1_line = find_line(buf, 'a.txt', c1_line + 1)
  r.assert_truthy(a1_line)
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, a1_line - 1, a1_line, false,
    { gsub(lines[a1_line], 'a%.txt', 'one.txt') })

  -- Find copy2/ (line shifted after expand)
  c2_line = find_line(buf, 'copy2/')
  r.assert_truthy(c2_line)
  -- Expand copy2/
  do_enter(c2_line)
  -- Rename a.txt → two.txt in copy2/
  local a2_line
  lines = buf_lines(buf)
  for i = c2_line + 1, #lines do
    if lines[i]:find('a.txt', 1, true) then a2_line = i; break end
  end
  r.assert_truthy(a2_line)
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, a2_line - 1, a2_line, false,
    { gsub(lines[a2_line], 'a%.txt', 'two.txt') })

  do_save()

  r.assert_truthy(isdir(tmp .. '/src'), 'src/ preserved')
  r.assert_truthy(isfile(tmp .. '/src/a.txt'), 'src/a.txt intact')
  r.assert_truthy(isdir(tmp .. '/copy1'), 'copy1/ exists')
  r.assert_truthy(isfile(tmp .. '/copy1/one.txt'), 'copy1/one.txt')
  r.assert_truthy(isfile(tmp .. '/copy1/b.txt'), 'copy1/b.txt')
  r.assert_truthy(isdir(tmp .. '/copy2'), 'copy2/ exists')
  r.assert_truthy(isfile(tmp .. '/copy2/two.txt'), 'copy2/two.txt')
  r.assert_truthy(isfile(tmp .. '/copy2/b.txt'), 'copy2/b.txt')
  r.assert_eq(readfile(tmp .. '/copy1/one.txt'), 'aaa')
  r.assert_eq(readfile(tmp .. '/copy2/two.txt'), 'aaa')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: deeply nested expand + rename in sub-dir')
-- ============================================================================

r.run('rename file two levels deep', function()
  local tmp = vim.fn.tempname()
  mkdir(tmp)
  mkdir(tmp .. '/a')
  mkdir(tmp .. '/a/b')
  writefile(tmp .. '/a/b/deep.txt', {'deep'})

  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Expand a/
  local a_line = find_line(buf, 'a/')
  r.assert_truthy(a_line)
  do_enter(a_line)

  -- Expand a/b/
  local b_line = find_line(buf, 'b/', a_line + 1)
  r.assert_truthy(b_line)
  do_enter(b_line)

  -- Rename deep.txt → renamed.txt
  local deep_line = find_line(buf, 'deep.txt', b_line + 1)
  r.assert_truthy(deep_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, deep_line - 1, deep_line, false,
    { gsub(lines[deep_line], 'deep%.txt', 'renamed.txt') })

  do_save()

  r.assert_truthy(isfile(tmp .. '/a/b/renamed.txt'), 'renamed.txt exists')
  r.assert_truthy(not exists(tmp .. '/a/b/deep.txt'), 'deep.txt gone')
  r.assert_eq(readfile(tmp .. '/a/b/renamed.txt'), 'deep')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: rename dir + create + delete + rename child simultaneously')
-- ============================================================================

r.run('all mixed operations in one dir', function()
  local tmp = vim.fn.tempname()
  mkdir(tmp)
  mkdir(tmp .. '/work')
  writefile(tmp .. '/work/keep.txt', {'keep'})
  writefile(tmp .. '/work/remove.txt', {'rm'})
  writefile(tmp .. '/work/rename_me.txt', {'ren'})

  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Rename work/ → proj/
  local work_line = find_line(buf, 'work/')
  r.assert_truthy(work_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, work_line - 1, work_line, false,
    { gsub(lines[work_line], 'work/', 'proj/') })

  -- Expand proj/
  do_enter(work_line)

  -- Delete remove.txt
  local rm_line = find_line(buf, 'remove.txt', work_line + 1)
  r.assert_truthy(rm_line)
  vim.api.nvim_buf_set_lines(buf, rm_line - 1, rm_line, false, {})

  -- Rename rename_me.txt → done.txt
  local ren_line = find_line(buf, 'rename_me.txt', work_line + 1)
  r.assert_truthy(ren_line)
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, ren_line - 1, ren_line, false,
    { gsub(lines[ren_line], 'rename_me%.txt', 'done.txt') })

  -- Add new file
  lines = buf_lines(buf)
  local _, _, wd = parse_line(lines[work_line])
  local child_indent = string.rep('  ', wd + 1)
  local insert_pos = work_line
  for i = work_line + 1, #lines do
    local _, _, d = parse_line(lines[i])
    if d <= wd then break end
    insert_pos = i
  end
  vim.api.nvim_buf_set_lines(buf, insert_pos, insert_pos, false,
    { child_indent .. 'added.txt' })

  do_save()

  r.assert_truthy(isdir(tmp .. '/proj'), 'proj/ exists')
  r.assert_truthy(not exists(tmp .. '/work'), 'work/ gone')
  r.assert_truthy(isfile(tmp .. '/proj/keep.txt'), 'keep.txt preserved')
  r.assert_truthy(not exists(tmp .. '/proj/remove.txt'), 'remove.txt gone')
  r.assert_truthy(not exists(tmp .. '/proj/rename_me.txt'), 'rename_me.txt gone')
  r.assert_truthy(isfile(tmp .. '/proj/done.txt'), 'done.txt exists')
  r.assert_truthy(isfile(tmp .. '/proj/added.txt'), 'added.txt created')
  r.assert_eq(readfile(tmp .. '/proj/keep.txt'), 'keep')
  r.assert_eq(readfile(tmp .. '/proj/done.txt'), 'ren')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: copy dir + expand + collapse + re-expand')
-- ============================================================================

r.run('children survive collapse/re-expand cycle', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Copy src/ → dst/
  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, src_line, src_line, false, { lines[src_line] })
  local copy_line = src_line + 1
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, copy_line - 1, copy_line, false,
    { gsub(lines[copy_line], 'src/', 'dst/') })

  -- Expand → collapse → re-expand
  do_enter(copy_line)
  local a_line = find_line(buf, 'a.txt', copy_line + 1)
  r.assert_truthy(a_line, 'a.txt visible after first expand')

  do_enter(copy_line) -- collapse

  local a_after_collapse = find_line(buf, 'a.txt', copy_line + 1)
  -- After collapse, children not visible in immediate subsequent lines of same depth
  -- (they belong to saved_children now)

  do_enter(copy_line) -- re-expand

  local a_after_reexpand = find_line(buf, 'a.txt', copy_line + 1)
  r.assert_truthy(a_after_reexpand, 'a.txt visible after re-expand')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: delete entire dir (unexpanded)')
-- ============================================================================

r.run('dir and all contents removed from disk', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Delete src/ line
  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  vim.api.nvim_buf_set_lines(buf, src_line - 1, src_line, false, {})

  do_save()

  r.assert_truthy(not exists(tmp .. '/src'), 'src/ gone')
  r.assert_truthy(not exists(tmp .. '/src/a.txt'), 'src/a.txt gone')
  r.assert_truthy(isfile(tmp .. '/top.txt'), 'top.txt preserved')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: rename file with path separator creates subdir')
-- ============================================================================

r.run('rename top.txt to sub/top.txt creates sub/', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Expand src/ so we have an expanded dir context
  local src_line = find_line(buf, 'src/')
  do_enter(src_line)

  -- Find a.txt in src/ and "rename" it to nested/a.txt (writes path separator)
  local a_line = find_line(buf, 'a.txt', src_line + 1)
  r.assert_truthy(a_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, a_line - 1, a_line, false,
    { gsub(lines[a_line], 'a%.txt', 'nested/a.txt') })

  do_save()

  r.assert_truthy(isdir(tmp .. '/src/nested'), 'src/nested/ created')
  r.assert_truthy(isfile(tmp .. '/src/nested/a.txt'), 'a.txt moved into nested/')
  r.assert_truthy(not exists(tmp .. '/src/a.txt'), 'old a.txt gone')
  r.assert_eq(readfile(tmp .. '/src/nested/a.txt'), 'aaa')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: duplicate detection blocks save')
-- ============================================================================

r.run('copy dir + expand + rename child to same name = duplicate error', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Copy src/ → dst/
  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, src_line, src_line, false, { lines[src_line] })
  local copy_line = src_line + 1
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, copy_line - 1, copy_line, false,
    { gsub(lines[copy_line], 'src/', 'dst/') })

  -- Expand dst/
  do_enter(copy_line)

  -- Rename b.txt → a.txt (creates duplicate with existing a.txt)
  local b_line = find_line(buf, 'b.txt', copy_line + 1)
  r.assert_truthy(b_line)
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, b_line - 1, b_line, false,
    { gsub(lines[b_line], 'b%.txt', 'a.txt') })

  -- do_save should error due to duplicate
  local ok, err = pcall(do_save)
  r.assert_truthy(not ok, 'should fail on duplicate')
  r.assert_truthy(err:find('duplicates detected'), 'error mentions duplicates')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: swap two file names in same dir')
-- ============================================================================

r.run('two files swapped within expanded dir', function()
  local tmp = vim.fn.tempname()
  mkdir(tmp)
  mkdir(tmp .. '/d')
  writefile(tmp .. '/d/A.txt', {'AAA'})
  writefile(tmp .. '/d/B.txt', {'BBB'})

  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Expand d/
  local d_line = find_line(buf, 'd/')
  r.assert_truthy(d_line)
  do_enter(d_line)

  -- Find A.txt and B.txt
  local lines = buf_lines(buf)
  local a_line, b_line
  for i = d_line + 1, #lines do
    local _, name = parse_line(lines[i])
    if name == 'A.txt' then a_line = i end
    if name == 'B.txt' then b_line = i end
  end
  r.assert_truthy(a_line)
  r.assert_truthy(b_line)

  -- Swap names
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, a_line - 1, a_line, false,
    { gsub(lines[a_line], 'A%.txt', 'B.txt') })
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, b_line - 1, b_line, false,
    { gsub(lines[b_line], 'B%.txt', 'A.txt') })

  do_save()

  r.assert_eq(readfile(tmp .. '/d/A.txt'), 'BBB')
  r.assert_eq(readfile(tmp .. '/d/B.txt'), 'AAA')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: rename children + collapse parent + re-expand + save')
-- ============================================================================

r.run('renames become MOVE (not COPY) after collapse/re-expand cycle', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Expand src/
  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  do_enter(src_line)

  -- Rename a.txt -> 1.txt
  local a_line = find_line(buf, 'a.txt', src_line + 1)
  r.assert_truthy(a_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, a_line - 1, a_line, false,
    { gsub(lines[a_line], 'a%.txt', '1.txt') })

  -- Rename b.txt -> 2.txt
  local b_line = find_line(buf, 'b.txt', src_line + 1)
  r.assert_truthy(b_line)
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, b_line - 1, b_line, false,
    { gsub(lines[b_line], 'b%.txt', '2.txt') })

  -- Collapse src/
  do_enter(src_line)
  -- Re-expand src/
  do_enter(src_line)

  do_save()

  r.assert_truthy(isfile(tmp .. '/src/1.txt'), 'src/1.txt exists')
  r.assert_truthy(isfile(tmp .. '/src/2.txt'), 'src/2.txt exists')
  r.assert_truthy(not exists(tmp .. '/src/a.txt'), 'src/a.txt gone (MOVE, not COPY)')
  r.assert_truthy(not exists(tmp .. '/src/b.txt'), 'src/b.txt gone (MOVE, not COPY)')
  r.assert_eq(readfile(tmp .. '/src/1.txt'), 'aaa')
  r.assert_eq(readfile(tmp .. '/src/2.txt'), 'bbb')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: expand + collapse (no edits) + delete sibling + save')
-- ============================================================================

r.run('collapsed dir children survive when a sibling is deleted', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Expand src/ (children match disk exactly).
  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  do_enter(src_line)

  -- Collapse src/ (has_diff=false path clears saved_children).
  do_enter(src_line)

  -- Delete the sibling top.txt line (simulating `dd`).
  local top_line = find_line(buf, 'top.txt')
  r.assert_truthy(top_line)
  vim.api.nvim_buf_set_lines(buf, top_line - 1, top_line, false, {})

  do_save()

  r.assert_truthy(not exists(tmp .. '/top.txt'), 'top.txt deleted (as requested)')
  r.assert_truthy(isfile(tmp .. '/src/a.txt'), 'src/a.txt preserved')
  r.assert_truthy(isfile(tmp .. '/src/b.txt'), 'src/b.txt preserved')
  r.assert_eq(readfile(tmp .. '/src/a.txt'), 'aaa')
  r.assert_eq(readfile(tmp .. '/src/b.txt'), 'bbb')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: expand + edit child + collapse (stashed) + reset_hunk + save')
-- ============================================================================

r.run('reset_hunk on collapsed dir keeps original children on disk', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  do_enter(src_line)

  -- Rename a.txt -> x.txt (edits get stashed on collapse).
  local a_line = find_line(buf, 'a.txt', src_line + 1)
  r.assert_truthy(a_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, a_line - 1, a_line, false,
    { gsub(lines[a_line], 'a%.txt', 'x.txt') })

  -- Collapse src/ so the edit lives in saved_children.
  do_enter(src_line)

  -- Invoke reset_hunk (<leader>gu) on src/ line to drop the stashed edit.
  vim.api.nvim_win_set_cursor(0, { src_line, 0 })
  local maps = vim.api.nvim_buf_get_keymap(buf, 'n')
  local reset_cb
  for _, m in ipairs(maps) do
    if m.lhs == '\\gu' then reset_cb = m.callback; break end
  end
  r.assert_truthy(reset_cb, '<leader>gu keymap not found')
  reset_cb()

  do_save()

  r.assert_truthy(isfile(tmp .. '/src/a.txt'), 'src/a.txt preserved (rename undone)')
  r.assert_truthy(isfile(tmp .. '/src/b.txt'), 'src/b.txt preserved')
  r.assert_truthy(not exists(tmp .. '/src/x.txt'), 'src/x.txt should not exist')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: expand + collapse (no edits) = no diff sign')
-- ============================================================================

r.run('expand then collapse leaves no spurious diff sign on directory', function()
  local tmp = make_fixture()
  local buf, session, _do_save, do_enter = open_and_helpers(tmp)

  local te_render = require('lu5je0.ext.sidebar.sources.files.fs-edit.render')

  -- Baseline: not modified on open.
  r.assert_eq(vim.bo[buf].modified, false, 'buffer not modified on open')

  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line, 'src/ not found')

  -- Expand src/
  do_enter(src_line)

  -- src/ is now expanded → still no diff sign expected.
  r.assert_eq(vim.bo[buf].modified, false, 'buffer not modified after expand')

  -- Collapse src/ (no edits inside)
  do_enter(src_line)

  -- Assertions on the session state.
  r.assert_eq(vim.bo[buf].modified, false, 'buffer not modified after expand+collapse (no edits)')

  local src_id = parse_line(buf_lines(buf)[src_line], session.folds)
  r.assert_truthy(src_id, 'src/ has id')
  local src_node = session.nodes[src_id]
  r.assert_truthy(src_node.loaded and #src_node.children > 0,
    'collapsed node keeps its children stash')
  model_mod.reconcile(session, buf_lines(buf))
  model_mod.diff(session) -- annotate wpath
  r.assert_eq(model_mod.has_hidden_pending(session, src_node), false,
    'no hidden pending under src/ after clean expand+collapse')

  r.assert_eq(model_mod.has_pending(session, buf_lines(buf)), false,
    'has_pending returns false after expand+collapse with no edits')

  -- Assertions on rendered signs / [+] virt_text. refresh_diff_signs has
  -- already been called synchronously by tree.enter; check its extmarks.
  local signs_on_src = {}
  for _, em in ipairs(vim.api.nvim_buf_get_extmarks(buf, te_render.sign_ns, 0, -1, { details = true })) do
    if em[2] + 1 == src_line then
      table.insert(signs_on_src, (em[4].sign_text or ''))
    end
  end
  r.assert_eq(#signs_on_src, 0,
    'no diff sign on src/ line (got: ' .. table.concat(signs_on_src, ',') .. ')')

  local plus_on_src = false
  for _, em in ipairs(vim.api.nvim_buf_get_extmarks(buf, te_render.hl_ns, 0, -1, { details = true })) do
    if em[2] + 1 == src_line and em[4].virt_text then
      local t = ''
      for _, chunk in ipairs(em[4].virt_text) do t = t .. chunk[1] end
      if t:find('%[%+%]') then plus_on_src = true; break end
    end
  end
  r.assert_eq(plus_on_src, false, 'no [+] virt_text on src/ line')

  -- Sanity: a fresh reconcile+diff sees zero actions, matching what the
  -- decoration refresh and storage.save see.
  model_mod.reconcile(session, buf_lines(buf))
  local actions = model_mod.diff(session)
  r.assert_eq(#actions, 0, 'diff on reconciled model is empty')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: expand + edit + collapse = diff sign preserved')
-- ============================================================================

r.run('edit inside expanded dir then collapse keeps diff sign', function()
  local tmp = make_fixture()
  local buf, session, _do_save, do_enter = open_and_helpers(tmp)

  local te_render = require('lu5je0.ext.sidebar.sources.files.fs-edit.render')

  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line, 'src/ not found')
  do_enter(src_line)

  -- Edit: rename a.txt → z.txt
  local a_line = find_line(buf, 'a.txt', src_line + 1)
  r.assert_truthy(a_line, 'a.txt not found')
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, a_line - 1, a_line, false,
    { gsub(lines[a_line], 'a%.txt', 'z.txt') })

  -- Collapse src/ (edits get stashed)
  do_enter(src_line)

  local src_id = parse_line(buf_lines(buf)[src_line], session.folds)
  r.assert_truthy(src_id, 'src/ has id')
  local src_node = session.nodes[src_id]
  r.assert_truthy(src_node.loaded and #src_node.children > 0, 'children stashed on collapse')
  model_mod.reconcile(session, buf_lines(buf))
  model_mod.diff(session) -- annotate wpath
  r.assert_eq(model_mod.has_hidden_pending(session, src_node), true,
    'hidden pending detected when stashed edits differ from disk')
  r.assert_eq(vim.bo[buf].modified, true, 'buffer modified after stashed edit')
  r.assert_eq(model_mod.has_pending(session, buf_lines(buf)), true,
    'has_pending returns true after stashed edit')

  -- A [+] virt_text must appear on the src/ line (dirty collapse).
  local plus_on_src = false
  for _, em in ipairs(vim.api.nvim_buf_get_extmarks(buf, te_render.hl_ns, 0, -1, { details = true })) do
    if em[2] + 1 == src_line and em[4].virt_text then
      local t = ''
      for _, chunk in ipairs(em[4].virt_text) do t = t .. chunk[1] end
      if t:find('%[%+%]') then plus_on_src = true; break end
    end
  end
  r.assert_eq(plus_on_src, true, '[+] virt_text appears on src/ after dirty collapse')

  -- At least one sign-column marker must appear on the src/ line (either the
  -- explicit saved_children_dirty marker or a rename marker from the z.txt line).
  local signs_on_src = {}
  for _, em in ipairs(vim.api.nvim_buf_get_extmarks(buf, te_render.sign_ns, 0, -1, { details = true })) do
    if em[2] + 1 == src_line then
      table.insert(signs_on_src, (em[4].sign_text or ''))
    end
  end
  r.assert_truthy(#signs_on_src > 0,
    'at least one diff sign on src/ after dirty collapse')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: rename file + recreate same name in one batch')
-- ============================================================================

r.run('move runs before create, original content preserved', function()
  local tmp = vim.fn.tempname()
  mkdir(tmp)
  writefile(tmp .. '/a.txt', {'AAA'})
  local buf, session, do_save = open_and_helpers(tmp)

  -- Rename a.txt -> b.txt, then add a brand-new line named a.txt.
  local lines = buf_lines(buf)
  local a_line = find_line(buf, 'a.txt')
  r.assert_truthy(a_line)
  lines[a_line] = gsub(lines[a_line], 'a%.txt', 'b.txt')
  table.insert(lines, 'a.txt')
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)

  do_save()

  r.assert_eq(readfile(tmp .. '/b.txt'), 'AAA', 'b.txt should hold the original content')
  r.assert_truthy(isfile(tmp .. '/a.txt'), 'a.txt should be recreated')
  r.assert_eq(readfile(tmp .. '/a.txt'), '', 'recreated a.txt should be empty')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: 3-cycle rename')
-- ============================================================================

r.run('a->b, b->c, c->a rotates contents without clobbering', function()
  local tmp = vim.fn.tempname()
  mkdir(tmp)
  writefile(tmp .. '/a.txt', {'AAA'})
  writefile(tmp .. '/b.txt', {'BBB'})
  writefile(tmp .. '/c.txt', {'CCC'})
  local buf, session, do_save = open_and_helpers(tmp)

  local lines = buf_lines(buf)
  for i, l in ipairs(lines) do
    if l:find('a.txt', 1, true) then
      lines[i] = gsub(l, 'a%.txt', 'b.txt')
    elseif l:find('b.txt', 1, true) then
      lines[i] = gsub(l, 'b%.txt', 'c.txt')
    elseif l:find('c.txt', 1, true) then
      lines[i] = gsub(l, 'c%.txt', 'a.txt')
    end
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)

  do_save()

  r.assert_eq(readfile(tmp .. '/a.txt'), 'CCC', 'a.txt should get c content')
  r.assert_eq(readfile(tmp .. '/b.txt'), 'AAA', 'b.txt should get a content')
  r.assert_eq(readfile(tmp .. '/c.txt'), 'BBB', 'c.txt should get b content')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: rename dir + expand + edit child + collapse + save')
-- ============================================================================

r.run('child edit inside collapsed renamed dir still applies', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- Rename src/ -> dst/
  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, src_line - 1, src_line, false,
    { gsub(lines[src_line], 'src/', 'dst/') })

  -- Expand dst/, rename a.txt -> a2.txt inside
  do_enter(src_line)
  local a_line = find_line(buf, 'a.txt', src_line + 1)
  r.assert_truthy(a_line)
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, a_line - 1, a_line, false,
    { gsub(lines[a_line], 'a%.txt', 'a2.txt') })

  -- Collapse dst/ so the child edit is stashed in saved_children
  do_enter(src_line)

  do_save()

  r.assert_truthy(isdir(tmp .. '/dst'), 'dst/ should exist')
  r.assert_truthy(isfile(tmp .. '/dst/a2.txt'), 'dst/a2.txt should exist (stashed rename applied)')
  r.assert_truthy(not exists(tmp .. '/dst/a.txt'), 'dst/a.txt should not exist')
  r.assert_truthy(isfile(tmp .. '/dst/b.txt'), 'dst/b.txt should exist')
  r.assert_eq(readfile(tmp .. '/dst/a2.txt'), 'aaa')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: phantom dir pasted then deleted = no stuck modified')
-- ============================================================================

r.run('buffer is clean again after phantom lines are removed', function()
  local tmp = make_fixture()
  local buf, session, _, do_enter = open_and_helpers(tmp)

  -- Duplicate the src/ line (yy+p), then <CR> on the copy to mint a phantom.
  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line)
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, src_line, src_line, false, { lines[src_line] })
  local copy_line = src_line + 1
  do_enter(copy_line)
  local has_copy_node = false
  for _, n in pairs(session.nodes) do
    if n.kind == 'copy' then has_copy_node = true break end
  end
  r.assert_truthy(has_copy_node, 'persistent copy node minted')
  r.assert_eq(vim.bo[buf].modified, true, 'buffer modified after phantom expansion')

  -- Delete the phantom dir line together with its children.
  local _, _, pdepth = parse_line(buf_lines(buf)[copy_line])
  local total = vim.api.nvim_buf_line_count(buf)
  local end_line = copy_line + 1
  while end_line <= total do
    local l = buf_lines(buf)[end_line]
    if l ~= '' and l:match('%S') then
      local _, _, d = parse_line(l)
      if d <= pdepth then break end
    end
    end_line = end_line + 1
  end
  vim.api.nvim_buf_set_lines(buf, copy_line - 1, end_line - 1, false, {})

  -- Nothing pending anymore: :w must clear modified (used to stay stuck).
  vim.cmd('write')
  r.assert_eq(vim.bo[buf].modified, false, 'modified clears once phantom lines are gone')
  r.assert_eq(model_mod.has_pending(session, buf_lines(buf)), false,
    'has_pending false after phantom deletion')
  r.assert_truthy(isdir(tmp .. '/src'), 'original src/ untouched')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: dir nested under new dirs resolves full path')
-- ============================================================================

r.run('expand under newa/newb registers expansion at the nested path', function()
  local tmp = make_fixture()
  local buf, session, _, do_enter = open_and_helpers(tmp)

  -- Restructure buffer: newa/ > newb/ > src(id) ; top.txt stays at root.
  local lines = buf_lines(buf)
  local src_text = lines[find_line(buf, 'src/')]
  local top_text = lines[find_line(buf, 'top.txt')]
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
    'newa/',
    '  newb/',
    '    ' .. src_text,
    top_text,
  })

  local sub_line = find_line(buf, 'src/')
  r.assert_truthy(sub_line)
  do_enter(sub_line)

  local sub_id = parse_line(buf_lines(buf)[sub_line])
  r.assert_truthy(session.nodes[sub_id] and session.nodes[sub_id].expanded,
    'expansion recorded on the node itself under nested new dirs')
  r.assert_truthy(find_line(buf, 'a.txt', sub_line + 1), 'children rendered under nested src/')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: preview_hunk anchors deletion next to collapsed dirs')
-- ============================================================================

r.run('deletion preview shows the removed file at the neighbor row', function()
  local tmp = vim.fn.tempname()
  mkdir(tmp)
  mkdir(tmp .. '/dirA')
  mkdir(tmp .. '/dirB')
  writefile(tmp .. '/dirA/c1.txt', {'c1'})
  writefile(tmp .. '/dirB/c2.txt', {'c2'})
  writefile(tmp .. '/z.txt', {'z'})
  local buf, session, _, do_enter = open_and_helpers(tmp)

  -- Expand then collapse both dirs (children stashed in saved_children).
  local a_line = find_line(buf, 'dirA/')
  do_enter(a_line)
  do_enter(a_line)
  local b_line = find_line(buf, 'dirB/')
  do_enter(b_line)
  do_enter(b_line)

  -- Delete z.txt, then preview at the neighbor row (dirB/).
  local z_line = find_line(buf, 'z.txt')
  r.assert_truthy(z_line)
  vim.api.nvim_buf_set_lines(buf, z_line - 1, z_line, false, {})
  local anchor = find_line(buf, 'dirB/')
  vim.api.nvim_win_set_cursor(0, { anchor, 0 })

  local preview_cb
  for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, 'n')) do
    if m.lhs == '\\gg' then preview_cb = m.callback; break end
  end
  r.assert_truthy(preview_cb, '<leader>gg keymap not found')
  preview_cb()

  local found = false
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(win).relative ~= '' then
      local plines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
      for _, l in ipairs(plines) do
        if l:find('%- z.txt') then found = true end
      end
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
  r.assert_truthy(found, "preview lists '- z.txt' for the deletion anchored at cursor row")

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: create failure notifies instead of silent no-op')
-- ============================================================================

r.run('create file under read-only dir reports an error', function()
  local tmp = vim.fn.tempname()
  mkdir(tmp)
  writefile(tmp .. '/keep.txt', {'k'})
  vim.uv.fs_chmod(tmp, tonumber('555', 8))
  local ok, err = pcall(function()
    local buf, session, do_save = open_and_helpers(tmp)
    local lines = buf_lines(buf)
    table.insert(lines, 'new.txt')
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)

    local notified = {}
    local orig_notify = vim.notify
    vim.notify = function(msg) notified[#notified + 1] = msg end
    do_save()
    vim.notify = orig_notify

    r.assert_truthy(#notified > 0, 'expected an error notification for failed create')
    r.assert_truthy(not exists(tmp .. '/new.txt'), 'new.txt not created')
  end)
  vim.uv.fs_chmod(tmp, tonumber('755', 8))
  vim.fn.delete(tmp, 'rf')
  if not ok then error(err) end
end)

-- ============================================================================
r.group('e2e: phantom edited + collapsed + deleted = no stuck modified')
-- ============================================================================

r.run('dirty stash of a deleted phantom does not pin modified', function()
  local tmp = make_fixture()
  local buf, session, _, do_enter = open_and_helpers(tmp)

  -- Duplicate src/, <CR> the copy to mint a phantom (auto-expands).
  local src_line = find_line(buf, 'src/')
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, src_line, src_line, false, { lines[src_line] })
  local copy_line = src_line + 1
  do_enter(copy_line)

  -- Edit a child inside the phantom, then collapse: dirty stash under shadow#id.
  local a_line = find_line(buf, 'a.txt', copy_line + 1)
  r.assert_truthy(a_line, 'phantom child a.txt not found')
  lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, a_line - 1, a_line, false,
    { gsub(lines[a_line], 'a%.txt', 'a9.txt') })
  do_enter(copy_line)
  r.assert_eq(vim.bo[buf].modified, true, 'buffer modified with dirty phantom stash')

  -- Delete the phantom dir line together with its (collapsed-invisible) row.
  vim.api.nvim_buf_set_lines(buf, copy_line - 1, copy_line, false, {})

  vim.cmd('write')
  r.assert_eq(vim.bo[buf].modified, false,
    'modified clears after deleting the phantom with a dirty stash')
  r.assert_eq(model_mod.has_pending(session, buf_lines(buf)), false,
    'has_pending false with orphan dirty phantom stash')
  r.assert_truthy(isdir(tmp .. '/src'), 'original src/ untouched')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: collapse after external file creation must not delete it')
-- ============================================================================

r.run('externally created file under collapsed dir survives save', function()
  local tmp = make_fixture()
  local buf, session, do_save, do_enter = open_and_helpers(tmp)

  -- expand src/, then a file appears on disk that fs-edit never displayed
  local src_line = find_line(buf, 'src/')
  do_enter(src_line)
  writefile(tmp .. '/src/external.txt', { 'ext' })

  -- collapse src/: the cache-vs-disk comparison must not register the
  -- external file into id_to_path (that would emit DELETE for it on save)
  do_enter(src_line)

  model_mod.reconcile(session, buf_lines(buf))
  local acts = model_mod.diff(session)
  for _, a in ipairs(acts) do
    r.assert_truthy(a.name ~= 'delete' or a.src ~= tmp .. '/src/external.txt',
      'no delete emitted for a file the user never saw')
  end

  do_save()
  r.assert_truthy(isfile(tmp .. '/src/external.txt'),
    'external.txt still on disk after save')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: session lifecycle')

r.run('reopening reuses the buffer and reloading keeps expanded directories', function()
  local tmp = make_fixture()
  local buf, session, _, enter = open_and_helpers(tmp)
  enter(find_line(buf, 'src/'))
  r.assert_truthy(find_line(buf, 'a.txt'))
  vim.cmd('enew')
  local other = vim.api.nvim_get_current_buf()
  fs_edit.open_dir(tmp, { replace = false, inplace = true })
  r.assert_eq(vim.api.nvim_get_current_buf(), buf)
  r.assert_truthy(fs_edit._sessions[buf] == session)
  r.assert_truthy(vim.api.nvim_buf_is_valid(other))
  r.assert_eq(#vim.api.nvim_get_autocmds({ event = 'BufWriteCmd', buffer = buf }), 1)
  writefile(tmp .. '/src/new.txt', { 'new' })
  vim.cmd('edit!')
  r.assert_truthy(find_line(buf, 'new.txt'))
  r.assert_eq(vim.bo[buf].modified, false)
  r.assert_eq(vim.wo.conceallevel, 3)
  vim.api.nvim_buf_delete(buf, { force = true })
  r.assert_truthy(fs_edit._sessions[buf] == nil)
  vim.fn.delete(tmp, 'rf')
end)

r.group('e2e: real :write goes through synchronous confirm')
-- ============================================================================

r.run(':write with queued y executes actions and clears modified in one pass', function()
  local tmp = make_fixture()
  local buf = select(1, open_and_helpers(tmp))

  local top_line = find_line(buf, 'top.txt')
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, top_line - 1, top_line, false,
    { gsub(lines[top_line], 'top%.txt', 'top2.txt') })

  -- confirm.show blocks on getcharstr; feed the confirmation up front so the
  -- whole BufWriteCmd completes synchronously (the :wq contract).
  vim.api.nvim_input('y')
  vim.cmd('write')

  r.assert_truthy(isfile(tmp .. '/top2.txt'), 'rename applied on disk')
  r.assert_truthy(not exists(tmp .. '/top.txt'), 'old name gone')
  r.assert_eq(vim.bo[buf].modified, false, 'modified cleared when :write returns')

  vim.fn.delete(tmp, 'rf')
end)

-- ============================================================================
r.group('e2e: open buffer follows moved file and stays writable')
-- ============================================================================

r.run('save after mv re-associates the open buffer (no E13)', function()
  local tmp = vim.fn.resolve(make_fixture())
  local file_path = tmp .. '/src/a.txt'

  vim.cmd('edit ' .. vim.fn.fnameescape(file_path))
  local file_buf = vim.api.nvim_get_current_buf()

  -- replace = false: the default would delete the pre-opened file buffer
  fs_edit.open_dir(tmp, { replace = false, inplace = true })
  local buf = vim.api.nvim_get_current_buf()
  local session = fs_edit._sessions[buf]
  local function do_save()
    local all_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    model_mod.reconcile(session, all_lines)
    local actions = model_mod.diff(session)
    if #actions == 0 then return end
    actions_mod.add_implicit_creates(actions, session.root_dir)
    actions_mod.execute_actions(actions)
    model_mod.rebuild(session, {})
  end
  local function do_enter(line_nr)
    vim.api.nvim_win_set_cursor(0, { line_nr, 0 })
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, 'n')) do
      if m.lhs == '<CR>' and m.callback then
        m.callback()
        return
      end
    end
  end

  local src_line = find_line(buf, 'src/')
  r.assert_truthy(src_line, 'src/ not found')
  do_enter(src_line)

  local a_line = find_line(buf, 'a.txt', src_line + 1)
  r.assert_truthy(a_line, 'a.txt not found')
  local lines = buf_lines(buf)
  vim.api.nvim_buf_set_lines(buf, a_line - 1, a_line, false,
    { gsub(lines[a_line], 'a%.txt', 'a2.txt') })

  do_save()

  r.assert_truthy(isfile(tmp .. '/src/a2.txt'), 'renamed file on disk')
  r.assert_truthy(not exists(file_path), 'old name gone')
  r.assert_eq(vim.api.nvim_buf_get_name(file_buf), tmp .. '/src/a2.txt',
    'open buffer renamed to new path')

  vim.cmd('buffer ' .. file_buf)
  vim.api.nvim_buf_set_lines(file_buf, 0, -1, false, { 'after move' })
  local wok, werr = pcall(vim.cmd.write)
  r.assert_truthy(wok, 'write must not raise E13: ' .. tostring(werr))
  r.assert_eq(readfile(tmp .. '/src/a2.txt'), 'after move', 'content lands in new file')
  r.assert_truthy(not exists(file_path), 'old file not recreated by save')

  vim.api.nvim_buf_delete(file_buf, { force = true })
  vim.fn.delete(tmp, 'rf')
end)

-- Real :write fixtures keep confirmation, execution and post-save rebuilding
-- in the path under test. PATH excludes q-trash so deletes stay inside tmp.
local function with_write_fixture(fn)
  local tmp = vim.fn.tempname()
  local ctx = { dir = tmp .. '/root', notifications = {} }
  local old_path, old_notify = vim.env.PATH, vim.notify
  local ok, err = xpcall(function()
    mkdir(ctx.dir)
    mkdir(tmp .. '/bin')
    local cp = vim.fn.exepath('cp')
    r.assert_truthy(cp ~= '', 'cp is required for filesystem tests')
    assert(vim.uv.fs_symlink(cp, tmp .. '/bin/cp'))
    vim.env.PATH = tmp .. '/bin'
    vim.notify = function(msg) ctx.notifications[#ctx.notifications + 1] = msg end

    function ctx.open()
      local buf, session, _, do_enter = open_and_helpers(ctx.dir)
      ctx.buf, ctx.session, ctx.do_enter = buf, session, do_enter
      return buf
    end

    function ctx.do_save()
      vim.api.nvim_input('y')
      local saved, save_err = pcall(vim.cmd.write)
      -- A no-op save has no prompt; do not leave its reply for the next input.
      while vim.fn.getchar(0) ~= 0 do end
      return saved, save_err
    end

    fn(ctx)
  end, debug.traceback)

  vim.env.PATH, vim.notify = old_path, old_notify
  if ctx.buf and vim.api.nvim_buf_is_valid(ctx.buf) then
    vim.api.nvim_buf_delete(ctx.buf, { force = true })
  end
  vim.uv.fs_chmod(ctx.dir, tonumber('755', 8))
  vim.fn.delete(tmp, 'rf')
  if not ok then error(err, 0) end
end

-- Separate Lua API edits into undo blocks, as distinct user inputs would be.
local function break_undo_block()
  local keys = vim.api.nvim_replace_termcodes('i<C-G>u<Esc>', true, false, true)
  vim.api.nvim_feedkeys(keys, 'nx', false)
end

r.group('e2e: pasting and renaming must preserve directory contents')

for _, mode in ipairs({ 'expanded', 'save first', 'fold', 'reopen', 'indent', 'indent then expand', 'never opened' }) do
  r.run('paste then rename: ' .. mode, function()
    with_write_fixture(function(t)
      mkdir(t.dir .. '/dir/nested')
      writefile(t.dir .. '/dir/nested/leaf', { 'leaf' })
      writefile(t.dir .. '/dir/old', { 'old' })
      writefile(t.dir .. '/source', { 'payload' })
      local buf = t.open()
      if mode ~= 'never opened' then
        t.do_enter(1)
        t.do_enter(2)
        if mode:find('indent') then t.do_enter(1) end
      end
      vim.api.nvim_feedkeys('Gyyggp', 'mx', false)
      if mode:find('indent') or mode == 'never opened' then vim.cmd('normal! >>') end
      if mode == 'save first' then assert(t.do_save()) end
      if mode == 'fold' or mode == 'reopen' then t.do_enter(1) end
      if mode == 'reopen' or mode == 'indent then expand' then
        t.do_enter(1)
        r.assert_truthy(find_line(buf, 'old'), 'expansion reveals the original children')
      end
      vim.api.nvim_buf_set_lines(buf, 0, 1, false, { gsub(buf_lines(buf)[1], 'dir/', 'renamed/') })
      model_mod.reconcile(t.session, buf_lines(buf))
      for _, action in ipairs(model_mod.diff(t.session)) do
        r.assert_truthy(action.name ~= 'delete', 'unexpected delete: ' .. tostring(action.src))
      end
      assert(t.do_save())
      r.assert_eq(readfile(t.dir .. '/renamed/old'), 'old')
      r.assert_eq(readfile(t.dir .. '/renamed/nested/leaf'), 'leaf')
      r.assert_eq(readfile(t.dir .. '/renamed/source'), 'payload')
      r.assert_eq(readfile(t.dir .. '/source'), 'payload')
      r.assert_eq(vim.bo[buf].modified, false)
    end)
  end)
end

r.run('cc renames a folded directory without discarding its identity or pending edits', function()
  with_write_fixture(function(t)
    mkdir(t.dir .. '/dir')
    writefile(t.dir .. '/dir/old', { 'keep' })
    writefile(t.dir .. '/src', { 'source' })
    t.open()
    t.do_enter(1)
    vim.api.nvim_feedkeys('Gyyggp', 'mx', false)
    t.do_enter(1)
    vim.api.nvim_feedkeys('ggccrenamed/' .. string.char(27), 'mx', false)
    assert(t.do_save())
    r.assert_eq(readfile(t.dir .. '/renamed/old'), 'keep')
    r.assert_eq(readfile(t.dir .. '/renamed/src'), 'source')
  end)
end)

r.run('P above an expanded directory pastes a sibling outside the preceding folded tree', function()
  with_write_fixture(function(t)
    mkdir(t.dir .. '/a')
    mkdir(t.dir .. '/b')
    writefile(t.dir .. '/a/old', { 'keep' })
    writefile(t.dir .. '/src', { 'source' })
    t.open()
    t.do_enter(1)
    t.do_enter(1)
    t.do_enter(2)
    vim.api.nvim_feedkeys('Gyy2ggP', 'mx', false)
    vim.cmd('normal! A2')
    assert(t.do_save())
    r.assert_eq(readfile(t.dir .. '/a/old'), 'keep')
    r.assert_eq(readfile(t.dir .. '/src2'), 'source')
  end)
end)

for _, operation in ipairs({ 'duplicate', 'reuse vacated name' }) do
  r.run('rename parent and ' .. operation, function()
    with_write_fixture(function(t)
      mkdir(t.dir .. '/dir')
      writefile(t.dir .. '/dir/f', { 'original' })
      local buf = t.open()
      t.do_enter(1)
      local lines = buf_lines(buf)
      local original = operation == 'duplicate' and lines[2] or '  f'
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
        gsub(lines[1], 'dir/', 'renamed/'), original, gsub(lines[2], ' f$', ' other'),
      })
      assert(t.do_save())
      r.assert_eq(readfile(t.dir .. '/renamed/other'), 'original')
      r.assert_eq(readfile(t.dir .. '/renamed/f'), operation == 'duplicate' and 'original' or '')
    end)
  end)
end

r.run('execute rechecks a previously clear plan before moving the parent', function()
  with_write_fixture(function(t)
    mkdir(t.dir .. '/dir')
    writefile(t.dir .. '/src', { 'payload' })
    local plan = {
      { name = 'move', src = t.dir .. '/dir', dst = t.dir .. '/renamed' },
      { name = 'copy', src = t.dir .. '/src', dst = t.dir .. '/renamed/f' },
    }
    local conflicts = actions_mod.detect_conflicts(plan)
    r.assert_eq(conflicts, {})
    writefile(t.dir .. '/dir/f', { 'created during preview' })
    r.assert_eq(actions_mod.execute_actions(plan), false)
    r.assert_eq(readfile(t.dir .. '/dir/f'), 'created during preview')
    r.assert_truthy(not exists(t.dir .. '/renamed'))
  end)
end)

for _, operation in ipairs({ 'move', 'copy', 'create' }) do
  r.run('a hidden destination conflict aborts the entire batch: ' .. operation, function()
    with_write_fixture(function(t)
      mkdir(t.dir .. '/dir')
      writefile(t.dir .. '/dir/f', { 'keep' })
      writefile(t.dir .. '/f', { 'source' })
      local buf = t.open()
      local lines = buf_lines(buf)
      local edited = { gsub(lines[1], 'dir/', 'renamed/'), operation == 'create' and '  f' or '  ' .. lines[2] }
      if operation ~= 'move' then table.insert(edited, lines[2]) end
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, edited)
      t.do_save()
      r.assert_truthy(not exists(t.dir .. '/renamed'), 'even the parent move must be blocked')
      r.assert_eq(readfile(t.dir .. '/dir/f'), 'keep')
      r.assert_eq(readfile(t.dir .. '/f'), 'source')
      r.assert_eq(vim.bo[buf].modified, true)
    end)
  end)
end

-- ============================================================================
r.group('e2e: snapshot guards')

for _, folded in ipairs { false, true } do
  r.run('reject a retyped nonempty directory without its ID, folded=' .. tostring(folded), function()
    with_write_fixture(function(t)
      mkdir(t.dir .. '/docs')
      writefile(t.dir .. '/docs/x', { 'keep' })
      local buf = t.open()
      if folded then
        t.do_enter(1)
        t.do_enter(1)
      end
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'docs/', 'other' })
      assert(t.do_save())
      r.assert_eq(vim.bo[buf].modified, true)
      r.assert_eq(readfile(t.dir .. '/docs/x'), 'keep')
      r.assert_eq(vim.fn.readdir(t.dir), { 'docs' })
    end)
  end)
end

for _, first in ipairs { 'alias', 'real' } do
  r.run('reject removing ' .. first .. '/x while another spelling retains it', function()
    with_write_fixture(function(t)
      mkdir(t.dir .. '/real')
      writefile(t.dir .. '/real/x', { 'keep' })
      assert(vim.uv.fs_symlink('real', t.dir .. '/alias'))
      local buf = t.open()
      t.do_enter(find_line(buf, 'real/'))
      t.do_enter(find_line(buf, 'alias/'))
      local row = find_line(buf, first .. '/')
      vim.api.nvim_buf_set_lines(buf, row, row + 1, false, {})
      assert(t.do_save())
      r.assert_eq(vim.bo[buf].modified, true)
      r.assert_eq(readfile(t.dir .. '/real/x'), 'keep')
    end)
  end)
end

for _, operation in ipairs { 'delete', 'move', 'copy' } do
  r.run('reject a replaced source before any writes: ' .. operation, function()
    with_write_fixture(function(t)
      local x = t.dir .. '/x'
      writefile(x, { 'old' })
      local buf = t.open()
      local line = buf_lines(buf)[1]
      local edited = { 'other' }
      if operation == 'copy' then table.insert(edited, line) end
      if operation ~= 'delete' then table.insert(edited, gsub(line, ' x$', ' y')) end
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, edited)
      assert(vim.uv.fs_rename(x, t.dir .. '/../original'))
      writefile(x, { 'replacement' })
      assert(t.do_save())
      r.assert_eq(vim.bo[buf].modified, true)
      r.assert_eq(vim.fn.readdir(t.dir), { 'x' })
      r.assert_eq(readfile(x), 'replacement')
    end)
  end)
end

r.run('an unopened ancestor protects a nested target of a visible link', function()
  with_write_fixture(function(t)
    mkdir(t.dir .. '/real/sub')
    writefile(t.dir .. '/real/sub/x', { 'keep' })
    assert(vim.uv.fs_symlink('real/sub', t.dir .. '/alias'))
    local buf = t.open()
    t.do_enter(find_line(buf, 'alias/'))
    local row = find_line(buf, ' x')
    vim.api.nvim_buf_set_lines(buf, row - 1, row, false, {})
    assert(t.do_save())
    r.assert_eq(vim.bo[buf].modified, true)
    r.assert_eq(readfile(t.dir .. '/real/sub/x'), 'keep')
  end)
end)

r.run('removing a hard link preserves its independently named sibling', function()
  with_write_fixture(function(t)
    writefile(t.dir .. '/x', { 'keep' })
    assert(vim.uv.fs_link(t.dir .. '/x', t.dir .. '/y'))
    local buf = t.open()
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, {})
    assert(t.do_save())
    r.assert_eq(vim.bo[buf].modified, false)
    r.assert_eq(vim.fn.readdir(t.dir), { 'y' })
    r.assert_eq(readfile(t.dir .. '/y'), 'keep')
  end)
end)

r.run('a replaced observed child prevents recursive removal of its parent', function()
  with_write_fixture(function(t)
    mkdir(t.dir .. '/docs')
    local path = t.dir .. '/docs/x'
    writefile(path, { 'old' })
    local buf = t.open()
    t.do_enter(1)
    t.do_enter(1)
    assert(vim.uv.fs_rename(path, t.dir .. '/../old'))
    writefile(path, { 'replacement' })
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, {})
    assert(t.do_save())
    r.assert_eq(vim.bo[buf].modified, true)
    r.assert_eq(readfile(path), 'replacement')
  end)
end)

r.run('a rename can reuse its old folded directory name for a new directory', function()
  with_write_fixture(function(t)
    mkdir(t.dir .. '/docs')
    writefile(t.dir .. '/docs/x', { 'keep' })
    local buf = t.open()
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { gsub(buf_lines(buf)[1], 'docs/', 'saved/'), 'docs/' })
    assert(t.do_save())
    r.assert_eq(vim.bo[buf].modified, false)
    r.assert_eq(readfile(t.dir .. '/saved/x'), 'keep')
    r.assert_eq(vim.fn.readdir(t.dir .. '/docs'), {})
  end)
end)

r.run('a failed real save rolls back moves and keeps edits pending', function()
  with_write_fixture(function(t)
    writefile(t.dir .. '/x', { 'original' })
    local buf = t.open()
    local renamed = gsub(buf_lines(buf)[1], ' x$', ' y')
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { renamed, string.rep('x', 300) })
    assert(t.do_save())
    r.assert_truthy(table.concat(t.notifications):find('create failed', 1, true))
    r.assert_eq(vim.bo[buf].modified, true)
    r.assert_eq(vim.fn.readdir(t.dir), { 'x' })
    r.assert_eq(readfile(t.dir .. '/x'), 'original')
    vim.api.nvim_buf_set_lines(buf, 1, 2, false, {})
    assert(t.do_save())
    r.assert_eq(vim.bo[buf].modified, false)
    r.assert_eq(readfile(t.dir .. '/y'), 'original')
  end)
end)

r.run('rollback never overwrites a late arrival at the original name', function()
  with_write_fixture(function(t)
    local src, dst = t.dir .. '/x', t.dir .. '/y'
    writefile(src, { 'original' })
    writefile(t.dir .. '/other', { 'other' })
    local publish = require('lu5je0.ext.sidebar.sources.files.fs-edit.publish')
    local original = publish.copy
    publish.copy = function()
      writefile(src, { 'external' })
      return false, 'interrupted'
    end
    local called, result = pcall(actions_mod.execute_actions, {
      { name = 'move', src = src, dst = dst },
      { name = 'copy', src = t.dir .. '/other', dst = t.dir .. '/extra' },
    })
    publish.copy = original
    assert(called, result)
    r.assert_eq(result, false)
    r.assert_eq(readfile(src), 'external')
    r.assert_eq(readfile(dst), 'original')
    r.assert_truthy(table.concat(t.notifications):find('Rollback incomplete', 1, true))
  end)
end)

r.run('trash failure before disposal restores staged names', function()
  with_write_fixture(function(t)
    local tx = require('lu5je0.ext.sidebar.sources.files.fs-edit.transaction')
    local src = t.dir .. '/x'
    writefile(src, { 'keep' })
    local system = vim.system
    vim.system = function(cmd)
      assert(cmd[1] == 'q-trash')
      return { wait = function() return { code = 1, stderr = 'refused' } end }
    end
    local called, ok, err = pcall(tx.run, {
      { name = 'delete', src = src },
      { name = 'create', dst = src },
    }, nil, true)
    vim.system = system
    assert(called, ok)
    r.assert_eq(ok, false)
    r.assert_truthy(err:find('refused', 1, true))
    r.assert_eq(vim.fn.readdir(t.dir), { 'x' })
    r.assert_eq(readfile(src), 'keep')
  end)
end)

r.run('rollback removes the staging directory before restoring its parent name', function()
  with_write_fixture(function(t)
    local tx = require('lu5je0.ext.sidebar.sources.files.fs-edit.transaction')
    local old, new = t.dir .. '/before', t.dir .. '/after'
    mkdir(old)
    writefile(old .. '/x', { 'keep' })
    local ok = tx.run({
      { name = 'move', src = old, dst = new },
      { name = 'delete', src = new .. '/x' },
      { name = 'create', dst = new .. '/' .. string.rep('x', 300) },
    }, nil, false)
    r.assert_eq(ok, false)
    r.assert_eq(vim.fn.readdir(t.dir), { 'before' })
    r.assert_eq(vim.fn.readdir(old), { 'x' })
    r.assert_eq(readfile(old .. '/x'), 'keep')
  end)
end)

r.run('cross-device move restores its source on a later failure', function()
  with_write_fixture(function(t)
    local publish = require('lu5je0.ext.sidebar.sources.files.fs-edit.publish')
    local old, new = t.dir .. '/before', t.dir .. '/after'
    mkdir(old)
    writefile(old .. '/x', { 'keep' })
    local inode = vim.uv.fs_lstat(old).ino
    local exclusive, simulated = publish.exclusive, false
    publish.exclusive = function(src, dst)
      if src == old and dst == new then
        simulated = true
        return false, 'cross-device', publish.EXDEV
      end
      return exclusive(src, dst)
    end
    local called, result = pcall(actions_mod.execute_actions, {
      { name = 'move', src = old, dst = new },
      { name = 'create', dst = new .. '/' .. string.rep('x', 300) },
    })
    publish.exclusive = exclusive
    assert(called, result)
    r.assert_truthy(simulated)
    r.assert_eq(result, false)
    r.assert_truthy(table.concat(t.notifications):find('create failed', 1, true))
    r.assert_eq(vim.fn.readdir(t.dir), { 'before' })
    r.assert_eq(vim.uv.fs_lstat(old).ino, inode)
    r.assert_eq(readfile(old .. '/x'), 'keep')
  end)
end)

r.run('failure after staging a delete restores the original tree', function()
  with_write_fixture(function(t)
    local path = t.dir .. '/x'
    writefile(path, { 'old' })
    writefile(t.dir .. '/y', { 'other' })
    local inode = vim.uv.fs_lstat(path).ino
    local ok = actions_mod.execute_actions {
      { name = 'delete', src = path },
      { name = 'move', src = t.dir .. '/y', dst = t.dir .. '/z' },
      { name = 'create', dst = path },
      { name = 'create', dst = t.dir .. '/nested/' },
      { name = 'copy', src = t.dir .. '/y', dst = t.dir .. '/duplicate' },
      { name = 'create', dst = t.dir .. '/nested/' .. string.rep('x', 300) },
    }
    r.assert_eq(ok, false)
    r.assert_eq(vim.fn.readdir(t.dir), { 'x', 'y' })
    r.assert_eq(readfile(path), 'old')
    r.assert_eq(vim.uv.fs_lstat(path).ino, inode)
    r.assert_eq(readfile(t.dir .. '/y'), 'other')
  end)
end)

r.group('e2e: failed writes preserve sources and pending edits')
-- ============================================================================

r.run('failed copy does not delete its source directory', function()
  with_write_fixture(function(t)
    mkdir(t.dir .. '/src')
    local source = t.dir .. '/src/file.txt'
    writefile(source, { 'irreplaceable content' })
    local buf = t.open()

    -- Materialize a copy, then remove the original directory from the tree.
    local src_row = find_line(buf, 'src/')
    local src_text = buf_lines(buf)[src_row]
    vim.api.nvim_buf_set_lines(buf, src_row, src_row, false,
      { gsub(src_text, 'src/', 'dst/') })
    t.do_enter(src_row + 1)
    vim.api.nvim_buf_set_lines(buf, src_row - 1, src_row, false, {})

    assert(vim.uv.fs_chmod(source, 0))
    t.do_save()

    r.assert_truthy(table.concat(t.notifications, '\n'):find('copy failed', 1, true),
      'the fixture must reach a real copy failure')
    r.assert_truthy(not exists(t.dir .. '/dst/file.txt'), 'failed copy has no destination')
    r.assert_truthy(isfile(source), 'failed copy must preserve src/file.txt instead of deleting src/')
    assert(vim.uv.fs_chmod(source, tonumber('644', 8)))
    r.assert_eq(readfile(source), 'irreplaceable content')
    r.assert_eq(vim.bo[buf].modified, true, 'failed save must remain pending')
  end)
end)

r.run('failed create keeps its buffer line and modified state for retry', function()
  with_write_fixture(function(t)
    writefile(t.dir .. '/keep.txt', { 'keep' })
    local buf = t.open()
    vim.api.nvim_buf_set_lines(buf, -1, -1, false, { 'new.txt' })
    assert(vim.uv.fs_chmod(t.dir, tonumber('555', 8)))

    t.do_save()
    assert(vim.uv.fs_chmod(t.dir, tonumber('755', 8)))

    r.assert_truthy(table.concat(t.notifications, '\n'):find('create failed', 1, true),
      'the fixture must reach a real create failure')
    r.assert_truthy(not exists(t.dir .. '/new.txt'), 'failed create has no destination')
    r.assert_eq(vim.bo[buf].modified, true, 'failed create must not clear modified')
    r.assert_truthy(find_line(buf, 'new.txt'), 'failed create must keep the pending line')

    local saved, err = t.do_save()
    r.assert_truthy(saved, tostring(err))
    r.assert_truthy(isfile(t.dir .. '/new.txt'), 'retry succeeds after permissions are restored')
  end)
end)

-- ============================================================================
r.group('e2e: rename conflicts preserve externally created targets')

for _, op in ipairs({ 'move', 'copy', 'create' }) do
  r.run(op .. ' cannot overwrite an entry arriving after the last lstat', function()
    with_write_fixture(function(t)
      local src, dst = t.dir .. '/src', t.dir .. '/dst'
      writefile(src, { 'original' })
      local action = { name = op, dst = dst }
      if op ~= 'create' then action.src = src end
      local lstat, probes, inserted = vim.uv.fs_lstat, 0, false
      vim.uv.fs_lstat = function(path)
        local stat = lstat(path)
        if path == dst then
          probes = probes + 1
          if probes == (op == 'create' and 1 or 2) then
            writefile(dst, { 'external' })
            inserted = true
          end
        end
        return stat
      end
      local ok, result = pcall(actions_mod.execute_actions, { action })
      vim.uv.fs_lstat = lstat
      assert(ok, result)
      r.assert_truthy(inserted)
      r.assert_eq(readfile(dst), 'external')
      r.assert_eq(readfile(src), 'original')
      r.assert_eq(result, false)
      r.assert_eq(vim.fn.readdir(t.dir), { 'dst', 'src' })
    end)
  end)
end
-- ============================================================================

for _, names in ipairs({ { 'foo', 'fo' }, { 'a', 'A' } }) do
  local src, dst = names[1], names[2]
  r.run(src .. ' -> ' .. dst .. ' distinguishes a case-only rename from a conflicting file', function()
    with_write_fixture(function(t)
      writefile(t.dir .. '/' .. src, { 'source content' })
      local buf = t.open()
      local case_only = src:lower() == dst:lower() and exists(t.dir .. '/' .. dst)
      if not case_only then
        -- The target appears after the snapshot, so it is not a requested deletion.
        writefile(t.dir .. '/' .. dst, { 'external target content' })
      end
      vim.api.nvim_buf_set_lines(buf, 0, 1, false,
        { gsub(buf_lines(buf)[1], src .. '$', dst) })

      t.do_save()

      if case_only then
        r.assert_eq(vim.fn.readdir(t.dir), { dst }, 'the directory entry must use the new spelling')
        r.assert_eq(readfile(t.dir .. '/' .. dst), 'source content')
        r.assert_eq(vim.bo[buf].modified, false)
        return
      end
      r.assert_eq(readfile(t.dir .. '/' .. dst), 'external target content',
        'rename conflict must preserve the external target')
      r.assert_truthy(isfile(t.dir .. '/' .. src), 'blocked rename keeps its source')
      r.assert_eq(readfile(t.dir .. '/' .. src), 'source content')
      r.assert_eq(vim.bo[buf].modified, true, 'blocked rename remains pending')
    end)
  end)
end

-- ============================================================================
r.group('e2e: reset and undo preserve file identity and hidden descendants')
-- ============================================================================

r.run('resetting a collapsed ancestor restores its loaded grandchild', function()
  with_write_fixture(function(t)
    mkdir(t.dir .. '/dir/sub')
    writefile(t.dir .. '/dir/sub/file.txt', { 'grandchild content' })
    local buf = t.open()
    t.do_enter(find_line(buf, 'dir/'))
    t.do_enter(find_line(buf, 'sub/'))
    local row = find_line(buf, 'file.txt')
    vim.api.nvim_buf_set_lines(buf, row - 1, row, false,
      { gsub(buf_lines(buf)[row], 'file%.txt', 'renamed.txt') })
    local dir_row = find_line(buf, 'dir/')
    t.do_enter(dir_row)

    vim.api.nvim_win_set_cursor(0, { dir_row, 0 })
    local reset
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, 'n')) do
      if m.lhs == '\\gu' then reset = m.callback; break end
    end
    r.assert_truthy(reset, '<leader>gu keymap not found')
    reset()
    local saved, err = t.do_save()
    r.assert_truthy(saved, tostring(err))

    r.assert_truthy(isfile(t.dir .. '/dir/sub/file.txt'),
      'reset must restore the grandchild instead of scheduling its deletion')
    r.assert_eq(readfile(t.dir .. '/dir/sub/file.txt'), 'grandchild content')
    r.assert_truthy(not exists(t.dir .. '/dir/sub/renamed.txt'), 'rename was reset')
  end)
end)

r.run('undo after save never exchanges an unrelated file with the renamed file', function()
  with_write_fixture(function(t)
    writefile(t.dir .. '/a', { 'AAA' })
    writefile(t.dir .. '/b', { 'BBB' })
    local buf = t.open()
    break_undo_block()
    local row = find_line(buf, ' a')
    vim.api.nvim_buf_set_lines(buf, row - 1, row, false,
      { gsub(buf_lines(buf)[row], 'a$', 'z') })
    break_undo_block()
    local saved, err = t.do_save()
    r.assert_truthy(saved, tostring(err))
    r.assert_eq(readfile(t.dir .. '/z'), 'AAA', 'initial rename succeeds')
    r.assert_eq(readfile(t.dir .. '/b'), 'BBB')

    break_undo_block()
    vim.cmd('undo')
    saved, err = t.do_save()
    r.assert_truthy(saved, tostring(err))

    r.assert_eq(readfile(t.dir .. '/b'), 'BBB', 'undo must not rebind old IDs to unrelated files')
    -- Either undo the rename or stop undo at the save boundary; never swap content.
    local renamed_path = exists(t.dir .. '/a') and (t.dir .. '/a') or (t.dir .. '/z')
    r.assert_eq(readfile(renamed_path), 'AAA', 'the renamed file retains its content')
  end)
end)

r.run('a yanked row still refers to the renamed file after saving changes the sort order', function()
  with_write_fixture(function(t)
    writefile(t.dir .. '/a', { 'AAA' })
    writefile(t.dir .. '/b', { 'BBB' })
    local buf = t.open()
    local a = buf_lines(buf)[1]
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { gsub(a, ' a$', ' z') })
    assert(t.do_save())
    vim.api.nvim_buf_set_lines(buf, -1, -1, false, { a })
    assert(t.do_save())
    r.assert_eq(readfile(t.dir .. '/a'), 'AAA')
    r.assert_eq(readfile(t.dir .. '/z'), 'AAA')
    r.assert_eq(readfile(t.dir .. '/b'), 'BBB')
    r.assert_eq(vim.bo[buf].modified, false)
  end)
end)

r.run('undoing expansion then saving another edit preserves the hidden child', function()
  with_write_fixture(function(t)
    mkdir(t.dir .. '/dir')
    writefile(t.dir .. '/dir/file.txt', { 'hidden content' })
    local buf = t.open()
    break_undo_block()
    t.do_enter(find_line(buf, 'dir/'))
    r.assert_truthy(find_line(buf, 'file.txt'), 'expansion shows the child')
    break_undo_block()
    vim.cmd('undo')
    r.assert_truthy(not find_line(buf, 'file.txt'), 'undo removes the expansion lines')

    vim.api.nvim_buf_set_lines(buf, -1, -1, false, { 'unrelated.txt' })
    local saved, err = t.do_save()
    r.assert_truthy(saved, tostring(err))

    r.assert_truthy(isfile(t.dir .. '/unrelated.txt'), 'the unrelated edit was saved')
    r.assert_truthy(isfile(t.dir .. '/dir/file.txt'),
      'undoing expansion must not become a deletion on the next save')
    r.assert_eq(readfile(t.dir .. '/dir/file.txt'), 'hidden content')
  end)
end)

-- ============================================================================
r.group('e2e: dangling symlinks can be edited')
-- ============================================================================

for _, operation in ipairs({ 'delete', 'rename' }) do
  r.run(operation .. ' operates on a dangling symlink itself', function()
    with_write_fixture(function(t)
      local target = t.dir .. '/missing-target'
      local link = t.dir .. '/link'
      assert(vim.uv.fs_symlink(target, link))
      local buf = t.open()
      r.assert_truthy(vim.uv.fs_lstat(link), 'the symlink itself exists')
      r.assert_truthy(not exists(link), 'the symlink target is missing')
      if operation == 'delete' then
        vim.api.nvim_buf_set_lines(buf, 0, -1, false, {})
      else
        vim.api.nvim_buf_set_lines(buf, 0, 1, false,
          { gsub(buf_lines(buf)[1], 'link$', 'renamed-link') })
      end

      local saved, err = t.do_save()
      r.assert_truthy(saved, tostring(err))

      r.assert_truthy(not vim.uv.fs_lstat(link),
        operation .. ' must not be blocked by the symlink target being missing')
      if operation == 'rename' then
        r.assert_eq(vim.uv.fs_readlink(t.dir .. '/renamed-link'), target,
          'rename preserves the symlink target')
      end
      r.assert_truthy(not exists(target), 'the missing target stays untouched')
      r.assert_eq(vim.bo[buf].modified, false, 'the operation completed')
    end)
  end)
end

r.group('e2e: directory view edits remain undoable without blocking real deletes')

r.run('undo past a second fold restores the first fold and its exact file contents', function()
  with_write_fixture(function(t)
    mkdir(t.dir .. '/dir/sub')
    writefile(t.dir .. '/dir/sub/old', { 'must survive' })
    writefile(t.dir .. '/src', { 'payload' })
    local buf = t.open()
    t.do_enter(1)
    t.do_enter(2)
    vim.api.nvim_feedkeys('Gyyggp', 'mx', false)
    t.do_enter(1)
    break_undo_block()
    t.do_enter(1)
    break_undo_block()
    local row = find_line(buf, 'old')
    vim.api.nvim_buf_set_lines(buf, row - 1, row, false, {})
    break_undo_block()
    t.do_enter(1)
    break_undo_block()
    for _ = 1, 3 do vim.cmd('silent undo') end
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, { gsub(buf_lines(buf)[1], 'dir/', 'renamed/') })
    assert(t.do_save())
    r.assert_eq(readfile(t.dir .. '/renamed/sub/old'), 'must survive')
    r.assert_eq(readfile(t.dir .. '/renamed/src'), 'payload')
    r.assert_eq(readfile(t.dir .. '/src'), 'payload')
  end)
end)

for _, relocate in ipairs({ true, false }) do
  r.run('edit through a relative link after ' .. (relocate and 'moving' or 'renaming') .. ' its parent', function()
    with_write_fixture(function(t)
      mkdir(t.dir .. '/A')
      -- The selected target lives outside the edited tree so the only
      -- view of its contents is through ref. Moving A redirects it inside.
      mkdir(t.dir .. '/../real')
      mkdir(t.dir .. '/real')
      assert(vim.uv.fs_symlink('../../real', t.dir .. '/A/ref'))
      writefile(t.dir .. '/../real/x', { 'selected' })
      writefile(t.dir .. '/real/x', { 'unrelated' })
      local buf = t.open()
      t.do_enter(1)
      t.do_enter(2)
      local l = buf_lines(buf)
      -- Omit x under A/ref. Only a change of depth redirects ../../real.
      local edited = relocate and { l[4], '  ' .. l[1], '  ' .. l[2], l[5] }
        or { gsub(l[1], 'A/', 'renamed/'), l[2], l[4], l[5] }
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, edited)
      assert(t.do_save())
      r.assert_eq(readfile(t.dir .. '/real/x'), 'unrelated')
      r.assert_eq(vim.bo[buf].modified, relocate)
      if relocate then
        r.assert_truthy(isdir(t.dir .. '/A'))
        r.assert_truthy(not exists(t.dir .. '/B/A'))
        r.assert_eq(readfile(t.dir .. '/../real/x'), 'selected')
      else
        r.assert_truthy(isdir(t.dir .. '/renamed'))
        r.assert_truthy(not exists(t.dir .. '/../real/x'))
      end
    end)
  end)
end

r.run('deleting an expanded and folded directory symlink only unlinks the symlink', function()
  with_write_fixture(function(t)
    local target = vim.fs.dirname(t.dir) .. '/target'
    mkdir(target .. '/sub')
    writefile(target .. '/sub/protected', { 'keep' })
    assert(vim.uv.fs_symlink(target, t.dir .. '/link'))
    local buf = t.open()
    t.do_enter(1)
    t.do_enter(2)
    t.do_enter(1)
    vim.api.nvim_buf_set_lines(buf, 0, 1, false, {})
    assert(t.do_save())
    r.assert_truthy(not vim.uv.fs_lstat(t.dir .. '/link'))
    r.assert_eq(readfile(target .. '/sub/protected'), 'keep')
  end)
end)

r.run('redo expansion then delete all children still deletes the files', function()
  with_write_fixture(function(t)
    mkdir(t.dir .. '/dir')
    writefile(t.dir .. '/dir/file.txt', { 'delete me' })
    local buf = t.open()
    break_undo_block()
    t.do_enter(find_line(buf, 'dir/'))
    break_undo_block()
    vim.cmd('undo')
    vim.cmd('redo')
    local row = find_line(buf, 'file.txt')
    r.assert_truthy(row, 'redo restores the expansion')
    vim.api.nvim_buf_set_lines(buf, row - 1, row, false, {})

    local saved, err = t.do_save()
    r.assert_truthy(saved, tostring(err))
    r.assert_truthy(isdir(t.dir .. '/dir'), 'directory remains')
    r.assert_truthy(not exists(t.dir .. '/dir/file.txt'), 'explicit child deletion is applied')
  end)
end)

r.run('undo collapse preserves an edited child through save', function()
  with_write_fixture(function(t)
    mkdir(t.dir .. '/dir')
    writefile(t.dir .. '/dir/file.txt', { 'keep me' })
    local buf = t.open()
    t.do_enter(find_line(buf, 'dir/'))
    local row = find_line(buf, 'file.txt')
    vim.api.nvim_buf_set_lines(buf, row - 1, row, false,
      { gsub(buf_lines(buf)[row], 'file%.txt', 'renamed.txt') })
    break_undo_block()
    t.do_enter(find_line(buf, 'dir/'))
    break_undo_block()
    vim.cmd('undo')
    r.assert_truthy(find_line(buf, 'renamed.txt'), 'undo restores the edited child line')

    local saved, err = t.do_save()
    r.assert_truthy(saved, tostring(err))
    r.assert_eq(readfile(t.dir .. '/dir/renamed.txt'), 'keep me')
    r.assert_truthy(not exists(t.dir .. '/dir/file.txt'), 'rename is applied once')
  end)
end)

r.group('e2e: directory identity across copies, replacement and swaps')

r.run('replacing a directory keeps selected children from both versions', function()
  with_write_fixture(function(t)
    for _, dir in ipairs({ 'A', 'B' }) do
      mkdir(t.dir .. '/' .. dir)
      writefile(t.dir .. '/' .. dir .. '/x', { dir .. 'x' })
      writefile(t.dir .. '/' .. dir .. '/y', { dir .. 'y' })
    end
    local buf = t.open()
    t.do_enter(2)
    t.do_enter(1)
    local l = buf_lines(buf)
    -- B replaces A. Keep the old A/x under the same name, and give
    -- B/x a new name in the re-created B. Retain both copies of A/y.
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
      gsub(l[4], 'B/', 'A/'), l[2], l[3], 'B/', gsub(l[5], ' x$', ' z'), l[3],
    })
    assert(t.do_save())
    r.assert_eq(readfile(t.dir .. '/A/x'), 'Ax')
    r.assert_eq(readfile(t.dir .. '/A/y'), 'Ay')
    r.assert_eq(readfile(t.dir .. '/B/z'), 'Bx')
    r.assert_eq(readfile(t.dir .. '/B/y'), 'Ay')
    r.assert_eq(vim.fn.readdir(t.dir), { 'A', 'B' })
    r.assert_eq(vim.bo[buf].modified, false)
  end)
end)

r.run('retyping a loaded directory header can still rename a retained child', function()
  with_write_fixture(function(t)
    mkdir(t.dir .. '/A')
    writefile(t.dir .. '/A/x', { 'keep' })
    writefile(t.dir .. '/A/y', { 'removed' })
    local buf = t.open()
    t.do_enter(1)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'A/', gsub(buf_lines(buf)[2], ' x$', ' z') })
    assert(t.do_save())
    r.assert_eq(readfile(t.dir .. '/A/z'), 'keep')
    r.assert_eq(vim.fn.readdir(t.dir .. '/A'), { 'z' })
    r.assert_eq(vim.bo[buf].modified, false)
  end)
end)

for _, nested in ipairs({ false, true }) do
  r.run('a compact path keeps its implicit parent' .. (nested and ' after an ancestor moves' or ''), function()
    with_write_fixture(function(t)
      local dir = nested and '/before/A' or '/A'
      mkdir(t.dir .. dir)
      writefile(t.dir .. dir .. '/x', { 'keep' })
      writefile(t.dir .. dir .. '/gone', { 'explicitly removed' })
      local buf = t.open()
      t.do_enter(1)
      if nested then t.do_enter(2) end
      local lines = buf_lines(buf)
      local keep = lines[find_line(buf, 'x')]:gsub('^  ', ''):gsub(' x$', ' A/y')
      local edited = nested and { gsub(lines[1], 'before/', 'after/'), keep } or { keep }
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, edited)
      assert(t.do_save())
      local moved = t.dir .. (nested and '/after/A' or '/A')
      r.assert_eq(readfile(moved .. '/y'), 'keep')
      r.assert_truthy(not exists(moved .. '/gone'))
      r.assert_truthy(not exists(moved .. '/x'))
      r.assert_eq(vim.bo[buf].modified, false)
    end)
  end)
end

r.run('indenting a new file under a duplicate preserves both trees', function()
  with_write_fixture(function(t)
    mkdir(t.dir .. '/src')
    writefile(t.dir .. '/src/old', { 'old' })
    local buf = t.open()
    local src = buf_lines(buf)[1]
    vim.api.nvim_buf_set_lines(buf, 1, 1, false, { gsub(src, 'src/', 'dst/'), '  new' })
    assert(t.do_save())
    r.assert_eq(readfile(t.dir .. '/src/old'), 'old')
    r.assert_eq(readfile(t.dir .. '/dst/old'), 'old')
    r.assert_truthy(isfile(t.dir .. '/dst/new'))
    r.assert_truthy(not exists(t.dir .. '/src/new'))
  end)
end)

r.run('a materialized copy replacing its original retains unchanged children and applies edits', function()
  with_write_fixture(function(t)
    mkdir(t.dir .. '/src/sub')
    writefile(t.dir .. '/src/sub/hidden', { 'nested' })
    writefile(t.dir .. '/src/keep', { 'keep' })
    writefile(t.dir .. '/src/gone', { 'explicitly removed' })
    local buf = t.open()
    vim.api.nvim_buf_set_lines(buf, 1, 1, false, { gsub(buf_lines(buf)[1], 'src/', 'dst/') })
    t.do_enter(2)
    -- Load descendants of the original after the copy took its snapshot.
    t.do_enter(1)
    t.do_enter(2)
    t.do_enter(1)
    local lines = buf_lines(buf)
    table.remove(lines, find_line(buf, 'gone'))
    table.remove(lines, 1)
    lines[1] = gsub(lines[1], 'dst/', 'src/')
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    assert(t.do_save())
    r.assert_eq(readfile(t.dir .. '/src/keep'), 'keep')
    r.assert_eq(readfile(t.dir .. '/src/sub/hidden'), 'nested')
    r.assert_truthy(not exists(t.dir .. '/src/gone'))
    r.assert_truthy(not exists(t.dir .. '/dst'))
  end)
end)

r.run('swapping directories and editing the incoming children preserves their payloads', function()
  with_write_fixture(function(t)
    for _, name in ipairs({ 'A', 'B' }) do
      mkdir(t.dir .. '/' .. name)
      writefile(t.dir .. '/' .. name .. '/x', { name .. 'x' })
      writefile(t.dir .. '/' .. name .. '/y', { name .. 'y' })
    end
    local buf = t.open()
    t.do_enter(2)
    t.do_enter(1)
    local l = buf_lines(buf)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
      gsub(l[1], 'A/', 'B/'), gsub(l[2], 'x$', 'y'), gsub(l[3], 'y$', 'x'),
      gsub(l[4], 'B/', 'A/'), l[5], l[6], gsub(l[2], 'x$', 'other'),
    })
    assert(t.do_save())
    r.assert_eq(readfile(t.dir .. '/B/y'), 'Ax')
    r.assert_eq(readfile(t.dir .. '/B/x'), 'Ay')
    r.assert_eq(readfile(t.dir .. '/A/x'), 'Bx')
    r.assert_eq(readfile(t.dir .. '/A/y'), 'By')
    r.assert_eq(readfile(t.dir .. '/A/other'), 'Ax')
  end)
end)

r.group('e2e: seeded filesystem comparisons')
local random_tests = dofile(vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h') .. '/fs_edit_random.lua')
random_tests(r, with_write_fixture)

r.finish()

