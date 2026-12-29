local source = vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, 'S').source:sub(2)))
local fixture = vim.fn.tempname()
local tests = vim.fs.joinpath(fixture, 'vim', 'tests')
vim.fn.mkdir(tests, 'p')

local ok, err = xpcall(function()
  for _, name in ipairs { 'run-tests.sh', 'status.lua' } do
    assert(vim.uv.fs_copyfile(vim.fs.joinpath(source, name), vim.fs.joinpath(tests, name)))
  end
  local failing = vim.fs.joinpath(tests, 'b_spec.lua')
  vim.fn.writefile({ 'assert(not vim.env.WAYLAND_DISPLAY and not vim.env.DISPLAY)', "print('passing output')" }, vim.fs.joinpath(tests, 'a_spec.lua'))
  vim.fn.writefile({ "print('failure details')", 'os.exit(7)' }, failing)
  vim.fn.writefile({ "dofile('tests/status.lua').skip('skip reason')" }, vim.fs.joinpath(tests, 'c_spec.lua'))

  local function run()
    return vim
      .system({ 'bash', vim.fs.joinpath(tests, 'run-tests.sh') }, {
        text = true,
        env = { NVIM_TEST_JOBS = '2', WAYLAND_DISPLAY = 'wayland-test', DISPLAY = ':99' },
      })
      :wait()
  end

  local result = run()
  assert(result.code == 1, result.stderr)
  local summary = assert(result.stdout:match('Test summary\n(.+)$'), result.stdout)
  assert(summary:match('PASS%s+%d+s%s+a_spec%.lua'), summary)
  assert(summary:match('FAIL%s+%d+s%s+b_spec%.lua %(exit 7%)'), summary)
  assert(summary:match('SKIP%s+%d+s%s+c_spec%.lua'), summary)
  assert(summary:find('1 passed, 1 failed, 1 skipped', 1, true), summary)
  assert(result.stdout:find('failure details', 1, true) and result.stdout:find('skip reason', 1, true), result.stdout)

  vim.fn.writefile({ 'os.exit(0)' }, failing)
  result = run()
  assert(result.code == 0 and result.stdout:find('2 passed, 0 failed, 1 skipped', 1, true), result.stdout)
  assert(not vim.uv.fs_stat(vim.fs.joinpath(tests, '.results')))
end, debug.traceback)

vim.fn.delete(fixture, 'rf')
assert(ok, err)
