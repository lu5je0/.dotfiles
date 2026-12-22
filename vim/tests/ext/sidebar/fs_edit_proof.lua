-- Input and output for the bounded Lua/Z3 comparison in fs_edit_proof.py.
vim.opt.runtimepath:prepend(vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h:h'))
local base = 'lu5je0.ext.sidebar.sources.files.fs-edit.'
local guard, safety = require(base .. 'guard'), require(base .. 'safety')
local cases = vim.json.decode(io.read('*a'))
local results = { lookup = {}, identities = {}, deletions = {} }
for i, plan in ipairs(cases.plans) do
  local row = {}
  for j, path in ipairs(cases.paths) do
    local origin, kind = safety.before(plan, #plan + 1, path)
    row[j] = origin or kind or 'absent'
  end
  results.lookup[i] = row
end
for i, pair in ipairs(cases.identities) do
  results.identities[i] = guard.matches(guard.identity(pair[1]), pair[2])
end
for i, case in ipairs(cases.deletions) do
  local disk, by_path = {}, {}
  for id, path in ipairs(cases.paths) do
    disk[id] = { path = path, tracked = path == case.tracked }
    by_path[path] = id
  end
  results.deletions[i] = safety.verify({ disk = disk, by_path = by_path, root = { children = {} } }, case.plan)
end
io.write(vim.json.encode(results))
