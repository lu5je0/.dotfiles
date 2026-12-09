-- Line-log algorithm tests
-- Usage: cd vim && nvim --headless -u NONE -l tests/ext/git/line-log/algorithm_spec.lua
--
-- Temporary Git repositories exercise the revision chain and line tracking.

local repo_root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h:h:h:h')
vim.opt.runtimepath:prepend(repo_root .. '/vim')

local blob_store = require('lu5je0.ext.git.line-log.blob-store')
local Block = require('lu5je0.ext.git.line-log.block')
local core = require('lu5je0.ext.git.line-log.core')

local fixture_cases = dofile(repo_root .. '/vim/tests/ext/git/line-log/fixtures.lua')
local passed = 0
local failed = 0
local color = {
  reset = '\27[0m',
  green = '\27[32m',
  red = '\27[31m',
}

local function run_fixture_case(tc)
  io.write(string.format('  fixture:%s ... ', tc.name))

  local tmp_root = vim.fn.tempname() .. '-line-log'
  assert(vim.fn.mkdir(tmp_root, 'p') == 1, 'failed to create temp dir: ' .. tmp_root)
  local repo = tmp_root .. '/repo'
  assert(vim.fn.mkdir(repo, 'p') == 1, 'failed to create repo dir: ' .. repo)

  local function run_git(args)
    local cmd = { 'git', '-C', repo }
    vim.list_extend(cmd, args)
    local result = vim.system(cmd, { text = true }):wait()
    if result.code ~= 0 then
      error((result.stderr or 'git command failed') .. '\ncmd: ' .. table.concat(cmd, ' '))
    end
    return result.stdout
  end

  local function write_file(rel_path, content)
    local path = repo .. '/' .. rel_path
    vim.fn.mkdir(vim.fn.fnamemodify(path, ':h'), 'p')
    local fd = assert(io.open(path, 'w'))
    fd:write(content)
    fd:close()
  end

  local commit_ids = {}
  local ok, err = pcall(function()
    run_git({ 'init', '-q' })
    run_git({ 'config', 'user.name', 'test' })
    run_git({ 'config', 'user.email', 'test@example.com' })

    for _, commit in ipairs(tc.commits) do
      if commit.rename then
        os.rename(repo .. '/' .. commit.rename.from, repo .. '/' .. commit.rename.to)
      end
      for rel_path, content in pairs(commit.writes or {}) do
        write_file(rel_path, content)
      end
      run_git({ 'add', '-A' })
      run_git({ 'commit', '-qm', commit.message })
      commit_ids[commit.id] = (run_git({ 'rev-parse', '--short=8', 'HEAD' }):gsub('%s+$', ''))
    end

    local head = (run_git({ 'rev-parse', 'HEAD' }):match('%x+'))
    local fixture_store = blob_store.for_repo(repo)
    local result = core.track_commits_sync({
      repo_root = repo,
      commit = head,
      file = tc.file,
      start_line = tc.start_line,
      end_line = tc.end_line,
      store = fixture_store,
    })

    local actual_revisions = {}
    for _, rev in ipairs(result.revisions) do
      actual_revisions[#actual_revisions + 1] = {
        hash = rev.hash,
        file = rev.file,
      }
    end
    local expected_revisions = {}
    for _, rev in ipairs(tc.expected_revisions) do
      expected_revisions[#expected_revisions + 1] = {
        hash = commit_ids[rev.id],
        file = rev.file,
      }
    end

    local actual_shown = result.shown_commits
    local expected_shown = vim.tbl_map(function(id)
      return commit_ids[id]
    end, tc.expected_commits)

    local same_revisions = vim.deep_equal(actual_revisions, expected_revisions)
    local same_shown = vim.deep_equal(actual_shown, expected_shown)

    if same_revisions and same_shown then
      io.write(string.format('%sPASS%s (%d revisions, %d commits)\n', color.green, color.reset, #actual_revisions, #actual_shown))
      passed = passed + 1
      return
    end

    io.write(string.format('%sFAIL%s\n', color.red, color.reset))
    io.write(string.format('    expected revisions: %s\n', vim.inspect(expected_revisions)))
    io.write(string.format('    actual revisions:   %s\n', vim.inspect(actual_revisions)))
    io.write(string.format('    expected commits:   %s\n', table.concat(expected_shown, ', ')))
    io.write(string.format('    actual commits:     %s\n', table.concat(actual_shown, ', ')))
    failed = failed + 1
  end)

  vim.fn.delete(tmp_root, 'rf')
  if not ok then
    io.write(string.format('%sERROR%s\n', color.red, color.reset))
    io.write(string.format('    %s\n', err))
    failed = failed + 1
  end
end

local function run_block_case(name, previous, current, first, last, expected)
  local block = Block.new(current, first, last):create_previous_block(previous)
  local actual = { block.start_line, block.end_line }
  if vim.deep_equal(actual, expected) then
    print('  ' .. name .. ' ... ' .. color.green .. 'PASS' .. color.reset)
    passed = passed + 1
  else
    print('  ' .. name .. ' ... ' .. color.red .. 'FAIL' .. color.reset)
    print('    expected ' .. vim.inspect(expected) .. ', got ' .. vim.inspect(actual))
    failed = failed + 1
  end
end

print('line-log algorithm tests')
print(string.rep('-', 60))
print()

run_block_case('IDEA matches the trailing blank line', { 'bravo', ' ', '' }, { '' }, 1, 1, { 3, 3 })
run_block_case(
  'IDEA aligns repeated lines around a short Unicode line',
  { '}', '}', '中文', 'y' },
  { '}', ' ', 'bravo', 'charlie', 'charlie', '}', '}', '}', 'y', '中文', ' ', 'alpha' },
  1,
  7,
  { 1, 3 }
)

for _, tc in ipairs(fixture_cases) do
  run_fixture_case(tc)
end

print(string.rep('-', 60))
print(string.format('Total: %d  Passed: %d  Failed: %d', passed + failed, passed, failed))

if failed > 0 then
  vim.cmd('cq 1')
else
  vim.cmd('qa!')
end
