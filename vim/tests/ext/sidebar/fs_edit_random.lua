-- Seeded differential tests. The oracle tracks paths and payloads only.
-- It never uses node IDs, diff or the filesystem planner to predict results.
local api = vim.api
local function scan(root)
  local result = {}
  for path, kind in vim.fs.dir(root, { depth = math.huge }) do
    result[path] = kind == 'directory' or table.concat(vim.fn.readfile(root .. '/' .. path, 'b'), '\n')
  end
  return result
end

local function inside(path, dir)
  return path == dir or vim.startswith(path, dir .. '/')
end

local function relocate(files, src, dst, copy)
  local out = {}
  for path, content in pairs(files) do
    if inside(path, src) then
      if dst then
        out[dst .. path:sub(#src + 1)] = content
      end
      if copy then
        out[path] = content
      end
    else
      out[path] = content
    end
  end
  return out
end

-- Read the visible tree independently from the editor's parser.
local function visible(lines)
  local parents = { [0] = '' }
  local all, dirs, files = {}, {}, {}
  for i, line in ipairs(lines) do
    local indent, name = line:match('^( *)(.*)$')
    local depth = #indent / 2
    name = name:gsub('^[/+%-]%d+ ', '')
    local dir = name:sub(-1) == '/'
    name = name:gsub('/$', '')
    local parent = parents[depth]
    local row = { i = i, depth = depth, parent = parent, name = name, path = parent .. name, dir = dir }
    all[i] = row
    table.insert(dir and dirs or files, row)
    if dir then
      parents[depth + 1] = row.path .. '/'
    end
  end
  return all, dirs, files
end

local function pick(list)
  if #list > 0 then
    return list[math.random(#list)]
  end
end

local function exercise(t, profile, seed, trace)
  math.randomseed(seed)
  for _, path in ipairs {
    'A/foo',
    'A/foo2',
    'A/alpha/one',
    'A/alpha/deep/hidden',
    'B/bar',
    'B/beta/two',
    'C/baz',
    'C/gamma/three',
    'A/same',
    'B/same',
    'C/same',
    'B/隐藏',
    'A/.secret',
    'home',
    'a.txt',
    'b.txt',
  } do
    local file = t.dir .. '/' .. path
    vim.fn.mkdir(vim.fs.dirname(file), 'p')
    assert(vim.fn.writefile({ path }, file, 'b') == 0)
  end
  local buf = t.open()
  local function read()
    return api.nvim_buf_get_lines(buf, 0, -1, false)
  end
  local function write(lines)
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  end
  local expected = scan(t.dir)
  local baseline = expected
  local undo, redo = {}, {}
  local function note(s)
    trace[#trace + 1] = s
  end

  local function history(command, from, to)
    local count = math.random(math.min(#from, command == 'undo' and 6 or #from))
    note(command .. ' ' .. count)
    for _ = 1, count do
      table.insert(to, { lines = read(), files = expected })
      local state = table.remove(from)
      vim.cmd('silent ' .. command)
      assert(vim.deep_equal(read(), state.lines), 'unexpected undo boundary')
      expected = state.files
    end
  end

  local function edit(step)
    local lines = read()
    if lines[1] == '' then
      return
    end
    local all, dirs, files = visible(lines)
    local key, row, name = math.random(100), pick(all), 'item' .. step
    local function last(r)
      local i = r.i
      while all[i + 1] and all[i + 1].depth > r.depth do
        i = i + 1
      end
      return i
    end
    local function renamed(r, new)
      return lines[r.i]:sub(1, -#r.name - (r.dir and 2 or 1)) .. new .. (r.dir and '/' or '')
    end

    if profile == 'undo' and key > 28 and key <= 50 and #undo > 0 then
      return history('undo', undo, redo)
    elseif profile == 'undo' and key > 28 and key <= 61 and #redo > 0 then
      return history('redo', redo, undo)
    end

    local before = { files = expected, lines = vim.list_extend({}, lines) }
    local toggle
    if profile == 'clone' and key <= 16 and #dirs > 0 and #dirs < 10 then
      row = pick(dirs)
      note('clone ' .. row.path .. ' to ' .. name)
      toggle = last(row) + 1
      table.insert(lines, toggle, renamed(row, name))
      expected = relocate(expected, row.path, row.parent .. name, true)
      write(lines)
    elseif key <= 28 and #dirs > 0 then
      row = pick(dirs)
      note('toggle ' .. row.path)
      toggle = row.i
    elseif profile == 'swap' and key <= 55 then
      local other = pick(vim.tbl_filter(function(r)
        return r ~= row and r.parent == row.parent and r.dir == row.dir
      end, all))
      if not other then
        return
      end
      note('swap ' .. row.path .. ' and ' .. other.path)
      lines[row.i], lines[other.i] = renamed(row, other.name), renamed(other, row.name)
      expected = relocate(relocate(relocate(expected, row.path, 'TEMP'), other.path, row.path), 'TEMP', other.path)
    elseif key <= 53 then
      if math.random(3) == 1 and #dirs > 0 then
        row = pick(dirs)
      end
      note('rename ' .. row.path .. ' to ' .. name)
      lines[row.i] = renamed(row, name)
      expected = relocate(expected, row.path, row.parent .. name)
    elseif key <= 82 and #dirs > 0 then
      local dst, copy = pick(dirs), key <= 69
      if copy or math.random(3) > 1 then
        row = pick(files)
      end
      if not row or inside(dst.path, row.path) then
        return
      end
      local target = dst.path .. '/' .. name
      note((copy and 'copy ' or 'move ') .. row.path .. ' to ' .. target)
      local block, pos = {}, dst.i
      for i = row.i, last(row) do
        local line = i == row.i and renamed(row, name) or lines[i]
        table.insert(block, string.rep('  ', dst.depth + 1) .. line:sub(1 + 2 * row.depth))
      end
      if not copy then
        for i = last(row), row.i, -1 do
          table.remove(lines, i)
        end
        if pos > row.i then
          pos = pos - #block
        end
      end
      for i, line in ipairs(block) do
        table.insert(lines, pos + i, line)
      end
      expected = relocate(expected, row.path, target, copy)
    elseif key <= 90 then
      local dst = pick(dirs)
      local path = dst and (dst.path .. '/' .. name) or name
      note('create ' .. path)
      table.insert(lines, dst and dst.i + 1 or 1, string.rep('  ', dst and dst.depth + 1 or 0) .. name)
      expected = vim.tbl_extend('error', expected, { [path] = '' })
    elseif #all > 4 then
      if profile ~= 'prune' and math.random(4) > 1 then
        row = pick(files)
      end
      if not row then
        return
      end
      note('remove ' .. row.path)
      for i = last(row), row.i, -1 do
        table.remove(lines, i)
      end
      expected = relocate(expected, row.path)
    else
      return
    end
    if toggle then
      t.do_enter(toggle)
    else
      write(lines)
    end
    table.insert(undo, before)
    redo = {}
  end

  local total = math.random(32, 60)
  for step = 1, total do
    vim.cmd('let &l:undolevels=&l:undolevels')
    edit(step)
    if step == total or (profile ~= 'undo' and step % 16 == 0 and step < total - 3) then
      note('save')
      assert(t.do_save())
      local actual = scan(t.dir)
      if vim.bo[buf].modified then
        local messages = table.concat(t.notifications, '\n')
        assert(messages:find('dependency cycle', 1, true), 'unexpected rejected save: ' .. messages)
        assert(vim.deep_equal(actual, baseline), 'a rejected plan modified the filesystem')
        return false
      end
      if not vim.deep_equal(actual, expected) then
        error('expected ' .. vim.inspect(expected) .. '\nfound ' .. vim.inspect(actual))
      end
      baseline, undo, redo = expected, {}, {}
    end
  end
  return true
end

return function(r, with_write_fixture)
  local start = tonumber(vim.env.FS_EDIT_SEED) or 2072
  local cases = tonumber(vim.env.FS_EDIT_CASES) or 4
  for _, profile in ipairs { 'undo', 'clone', 'prune', 'swap' } do
    r.run('random operations: ' .. profile, function()
      local blocked = 0
      for seed = start, start + cases - 1 do
        local trace = {}
        local ok, err = pcall(with_write_fixture, function(t)
          if not exercise(t, profile, seed, trace) then
            blocked = blocked + 1
          end
        end)
        if not ok then
          error(('seed %d: %s\n%s'):format(seed, table.concat(trace, ', '), err))
        end
      end
      io.write(('%d completed, %d cycles rejected without writes ... '):format(cases - blocked, blocked))
    end)
  end
end
