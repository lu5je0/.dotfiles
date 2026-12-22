-- Exhaust the possible destinations for four initial payloads. The input
-- grammar uses one canonical row order, with optional parent replacements.
local dir = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h')
vim.opt.runtimepath:prepend(vim.fn.fnamemodify(dir, ':h:h:h'))
local h = dofile(dir .. '/helpers.lua')
local r = h.make_runner()
local mod = 'lu5je0.ext.sidebar.sources.files.fs-edit.'
local model, actions = require(mod .. 'model'), require(mod .. 'actions')
local safety = require(mod .. 'safety')
local guard = require(mod .. 'guard')

-- Forward interpreter. A payload is its original path, '' is a new file,
-- true is a directory. Never use the planner's path-rewinding code here.
local function simulate(initial, plan)
  local fs = vim.tbl_extend('error', {}, initial)
  local paths = vim.tbl_extend('error', {}, initial)
  for i, a in ipairs(plan) do
    local dst = a.dst and a.dst:gsub('/$', '')
    if a.src then
      assert(fs[a.src], 'missing ' .. a.src)
    end
    if dst then
      paths[dst] = true
      local mkdir = a.name == 'create' and a.dst ~= dst
      assert(not fs[dst] or (mkdir and fs[dst] == true), 'overwrite ' .. dst)
      assert(fs[vim.fs.dirname(dst)] == true, 'missing parent of ' .. dst)
      if a.name == 'create' then
        fs[dst] = mkdir or ''
      end
    end
    if a.src then
      local written = {}
      for path, value in pairs(fs) do
        if path == a.src or vim.startswith(path, a.src .. '/') then
          if dst then
            written[dst .. path:sub(#a.src + 1)] = value
          end
          if a.name ~= 'copy' then
            fs[path] = nil
          end
        end
      end
      fs = vim.tbl_extend('error', fs, written)
    end
    -- Check the Lua query against the independently computed prefix,
    -- including vacated names and every temporary swap position.
    for path in pairs(paths) do
      local origin, kind = safety.before(plan, i + 1, path)
      local predicted = kind == 'directory' or (kind == 'file' and '') or initial[origin]
      assert(fs[path] == predicted, 'bad step ' .. i .. ' at ' .. path)
    end
  end
  return fs
end

local function enumerate(root, dirs, names)
  local initial, slots, parents = { [root] = true }, {}, {}
  for _, dir in ipairs(dirs) do
    local parent = dir == '' and root or root .. '/' .. dir
    vim.fn.mkdir(parent, 'p')
    initial[parent] = true
    parents[dir] = parent
    for _, name in ipairs(names) do
      local path = parent .. '/' .. name
      assert(vim.fn.writefile({ path }, path) == 0)
      initial[path] = path
      slots[#slots + 1] = { dir = dir, name = name, path = path }
    end
  end
  local m = model.new(root)
  model.rebuild(m, initial)
  local base = #slots + 2
  local function row(path, name)
    return '/' .. assert(m.by_path[path]) .. ' ' .. name
  end

  return function(permutation)
    for state = 0, base ^ #slots - 1 do
      local lines, expected, last, remaining = {}, { [root] = true }, nil, state
      for _, slot in ipairs(slots) do
        local name, folder = slot.name, slot.dir
        local indent = folder == '' and '' or '  '
        if folder ~= '' and folder ~= last then
          local p = permutation[folder]
          lines[#lines + 1] = p and ('+' .. m.by_path[parents[p]] .. ' ' .. folder .. '/') or (folder .. '/')
          expected[parents[folder]] = true
          last = folder
        end
        -- 0 = absent, 1 = new empty file, 2..5 = an original payload.
        local digit = remaining % base
        remaining = math.floor(remaining / base)
        if digit > 0 then
          local src = slots[digit - 1]
          lines[#lines + 1] = indent .. (src and row(src.path, name) or name)
          expected[slot.path] = src and src.path or ''
        end
      end
      model.reconcile(m, lines)
      local acts = model.diff(m)
      actions.add_implicit_creates(acts, root)
      local context = table.concat(lines, ' | ')
      local plan = assert(actions.plan_actions(acts), 'cycle: ' .. context)
      local conflicts = actions.detect_conflicts(plan)
      assert(not next(conflicts), 'conflict: ' .. context)
      local accepted, reason = guard.check(m, plan)
      if not accepted then error(context .. ': ' .. reason) end
      r.assert_eq(simulate(initial, plan), expected, context)
    end
    io.write(('%d completed ... '):format(base ^ #slots))
  end
end

local tmp = vim.fn.tempname()
local flat = enumerate(tmp .. '/flat', { '' }, { 'a', 'b', 'c', 'd' })
local nested = enumerate(tmp .. '/nested', { 'A', 'B' }, { 'x', 'y' })
r.group('fs-edit: exhaustive payload and destination check')
r.run('flat files', function()
  flat({})
end)
r.run('two directories', function()
  nested({ A = 'A', B = 'B' })
end)
r.run('swapped directories', function()
  nested({ A = 'B', B = 'A' })
end)
for _, p in ipairs { { A = 'A' }, { B = 'B' }, { A = 'B' }, { B = 'A' }, {} } do
  r.run('recreate missing parent IDs, keep ' .. h.dump(p), function()
    nested(p)
  end)
end
vim.fn.delete(tmp, 'rf')
r.finish()
