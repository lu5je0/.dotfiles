-- History Tig graph tests
-- Usage: cd vim && nvim --headless -u NONE -l tests/ext/sidebar/sources/history/graph_spec.lua

local repo_root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h:h:h:h:h')
vim.opt.runtimepath:prepend(repo_root .. '/vim')

local tig = require('lu5je0.ext.sidebar.sources.history.tig')

local passed = 0
local failed = 0
local function verify_rows(rows, commits)
  assert(#rows == #commits, 'each commit must have one graph row')
  for _, row in ipairs(rows) do
    local raw = {}
    for _, cell in ipairs(row.cells) do raw[#raw + 1] = cell.text end
    assert(row.text == table.concat(raw):sub(2), 'display must omit the first padding byte like Tig draw_graph_utf8')
    assert(row.width == vim.fn.strdisplaywidth(row.text))
    local offset = 0
    for _, span in ipairs(row.spans) do
      assert(span.first == offset and span.last > span.first, 'display highlights must remain aligned')
      offset = span.last
    end
    assert(offset == #row.text)
  end
end

-- Golden cells captured from unmodified Tig 2.6.0 graph-v2.c, including
-- its color IDs. No Tig binary or network access is required by the tests.
local fixtures_path = repo_root .. '/vim/tests/ext/sidebar/sources/history/tig-fixtures.json'
local fixtures = vim.json.decode(table.concat(vim.fn.readfile(fixtures_path), '\n'))
for _, fixture in ipairs(fixtures) do
  local rows = tig.build(fixture.commits)
  local cells = {}
  for _, row in ipairs(rows) do cells[#cells + 1] = row.cells end
  verify_rows(rows, fixture.commits)
  if vim.deep_equal(cells, fixture.expected) then
    passed = passed + 1
    io.write('  Tig v2 ' .. fixture.name .. ' ... PASS\n')
  else
    failed = failed + 1
    io.write('  Tig v2 ' .. fixture.name .. ' ... FAIL\n')
  end
end

io.write(string.format('\nproject-log graphs: %d passed, %d failed\n', passed, failed))
if failed > 0 then
  os.exit(1)
end
