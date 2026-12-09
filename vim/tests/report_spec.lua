local source = vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, 'S').source:sub(2)))
local repo = vim.fn.tempname()
local tests = vim.fs.joinpath(repo, 'vim', 'tests')
local results = vim.fs.joinpath(tests, '.results')
vim.fn.mkdir(tests, 'p')

local function write(path, lines)
  assert(vim.fn.writefile(lines, path) == 0)
end

local function start(args)
  return vim.system(args, { cwd = repo, text = true, env = { NVIM_TEST_JOBS = '2', NVIM_TEST_FILTER = '' } })
end

local function expect(code, ...)
  local result = start({ ... }):wait()
  assert(result.code == code, (result.stdout or '') .. (result.stderr or ''))
end

local runner = vim.fs.joinpath(tests, 'run-tests.sh')
local function latest()
  return vim.json.decode(table.concat(vim.fn.readfile(vim.fs.joinpath(results, 'latest.json')), '\n'))
end

local ok, err = xpcall(function()
  for _, name in ipairs { 'run-tests.sh', 'report.lua', 'status.lua' } do
    local target = vim.fs.joinpath(tests, name)
    assert(vim.uv.fs_copyfile(vim.fs.joinpath(source, name), target))
  end
  write(vim.fs.joinpath(repo, '.gitignore'), { '/vim/tests/.results/' })
  write(vim.fs.joinpath(tests, 'a_spec.lua'), { "print('example passing log')" })
  write(vim.fs.joinpath(tests, 'b_spec.lua'), { 'os.exit(7)' })
  write(vim.fs.joinpath(tests, 'c_spec.lua'), { "dofile('tests/status.lua').skip('example skip')" })
  write(vim.fs.joinpath(tests, 'd_spec.lua'), { "dofile('tests/status.lua').skip('skipped subcase', true)" })
  expect(0, 'git', 'init', '-q')
  expect(0, 'git', 'add', '.')
  expect(0, 'git', '-c', 'user.name=Test', '-c', 'user.email=test@example.com', 'commit', '-qm', 'fixture')
  expect(2, 'bash', runner, '--check-results')
  expect(1, 'bash', runner)

  local first = latest()
  assert(first.reusable and not first.context.snapshot.dirty)
  assert(vim.deep_equal(first.counts, { passed = 2, failed = 1, skipped = 1, partial_skips = 1 }))
  assert(first.specs[1].path == 'a_spec.lua' and first.specs[1].status == 'passed')
  assert(first.specs[2].status == 'failed' and first.specs[2].exit_code == 7)
  assert(first.specs[3].status == 'skipped' and first.specs[3].skips[1] == 'example skip')
  assert(first.specs[4].status == 'passed' and first.specs[4].skips[1] == 'skipped subcase')
  assert(vim.fn.readfile(vim.fs.joinpath(results, first.specs[1].log))[1] == 'example passing log')
  expect(1, 'bash', runner, '--check-results')
  write(vim.fs.joinpath(results, first.run_id, 'ignored_spec.lua'), { 'os.exit(1)' })
  local in_progress = assert(vim.uv.fs_mkdtemp(vim.fs.joinpath(results, 'run.XXXXXX')))

  local untracked = vim.fs.joinpath(repo, 'new file.txt')
  write(untracked, { 'untracked' })
  expect(2, 'bash', runner, '--check-results')
  write(vim.fs.joinpath(tests, 'b_spec.lua'), { 'os.exit(0)' })
  expect(0, 'bash', runner)
  local second = latest()
  assert(second.reusable and second.context.snapshot.dirty and second.counts.failed == 0)
  assert(second.run_id ~= first.run_id and not vim.uv.fs_stat(vim.fs.joinpath(results, first.run_id)))
  assert(vim.uv.fs_stat(vim.fs.joinpath(results, second.specs[1].log)))
  assert(vim.uv.fs_stat(in_progress), 'a pending run must keep its files')
  expect(0, 'bash', runner, '--check-results')
  expect(0, 'git', 'add', '--', untracked)
  expect(2, 'bash', runner, '--check-results')
  expect(0, 'git', 'restore', '--staged', '--', untracked)
  expect(0, 'bash', runner, '--check-results')

  local concurrent = { start { 'bash', runner }, start { 'bash', runner } }
  for _, job in ipairs(concurrent) do
    local result = job:wait()
    assert(result.code == 0, result.stderr)
  end
  local current = latest()
  for name, kind in vim.fs.dir(results) do
    if kind == 'directory' then
      assert(name == current.run_id or name == vim.fs.basename(in_progress), 'unexpected retained result: ' .. name)
    end
  end
  assert(vim.uv.fs_stat(vim.fs.joinpath(results, current.specs[1].log)))

  write(untracked, { 'edited untracked' })
  expect(2, 'bash', runner, '--check-results')

  write(vim.fs.joinpath(tests, 'b_spec.lua'), { "vim.fn.writefile({ 'changed during the run' }, '../changed.txt')" })
  expect(0, 'bash', runner)
  assert(not latest().context_unchanged and not latest().reusable)
  expect(2, 'bash', runner, '--check-results')
end, debug.traceback)

vim.fn.delete(repo, 'rf')
assert(ok, err)
