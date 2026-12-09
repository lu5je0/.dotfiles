local uv = vim.uv
local action, root, run_dir = unpack(arg)
local tests_dir = vim.fs.joinpath(root, 'vim', 'tests')
local results_dir = vim.fs.joinpath(tests_dir, '.results')
local latest = vim.fs.joinpath(results_dir, 'latest.json')
local schema_version = 1

local function git(cwd, ...)
  local result = vim.system({ 'git', '-c', 'core.fsmonitor=false', ... }, { cwd = cwd }):wait()
  assert(result.code == 0, result.stderr)
  return result.stdout
end

local function read(path)
  local file = assert(io.open(path, 'rb'))
  local data = assert(file:read('*a'))
  assert(file:close())
  return data
end

local function write_json(path, data)
  assert(vim.fn.writefile({ vim.json.encode(data) }, path) == 0, '无法写入 ' .. path)
end

local function snapshot()
  local diff_flags = { '--binary', '--no-ext-diff', '--no-textconv', '--no-color', '--no-renames' }
  local staged = git(root, 'diff', '--cached', 'HEAD', unpack(diff_flags))
  local unstaged = git(root, 'diff', unpack(diff_flags))
  local others = vim.split(git(root, 'ls-files', '--others', '--exclude-standard', '-z'), '\0', { plain = true, trimempty = true })
  table.sort(others)
  local changes = { vim.fn.sha256(staged), vim.fn.sha256(unstaged) }
  for _, name in ipairs(others) do
    local path = vim.fs.joinpath(root, name)
    local stat = assert(uv.fs_lstat(path), '生成测试快照时文件已变更: ' .. name)
    local digest = ''
    if stat.type == 'file' then
      digest = vim.trim(git(root, 'hash-object', '--no-filters', '--', name))
    elseif stat.type == 'link' then
      digest = vim.fn.sha256(assert(uv.fs_readlink(path)))
    end
    changes[#changes + 1] = vim.json.encode { name, stat.mode, digest }
  end
  return {
    commit = vim.trim(git(root, 'rev-parse', 'HEAD')),
    dirty = staged ~= '' or unstaged ~= '' or #others > 0,
    changes_sha256 = vim.fn.sha256(table.concat(changes, '\n')),
  }
end

local function executable(name)
  local path = vim.fn.exepath(name)
  if path == '' then
    return vim.NIL
  end
  local stat = assert(uv.fs_stat(path))
  return { path = path, modified = stat.mtime, size = stat.size }
end

local function environment()
  local tools = {}
  for _, name in ipairs { 'nvim', 'git', 'node', 'curl', 'luajit' } do
    tools[name] = executable(name)
  end
  local plugins = {}
  local data_dir = vim.fn.stdpath('data')
  for _, name in ipairs { 'lazy.nvim', 'gitsigns.nvim', 'glance.nvim', 'nvim-lspconfig', 'which-key.nvim' } do
    local path = vim.fs.joinpath(data_dir, 'lazy', name)
    if uv.fs_stat(vim.fs.joinpath(path, '.git')) then
      plugins[name] = {
        commit = vim.trim(git(path, 'rev-parse', 'HEAD')),
        changes_sha256 = vim.fn.sha256(git(path, 'diff', 'HEAD', '--binary', '--no-ext-diff', '--no-textconv', '--no-color')),
      }
    else
      plugins[name] = uv.fs_stat(path) and 'installed' or vim.NIL
    end
  end
  local host = uv.os_uname()
  local test_bin = vim.env.NVIM_TEST_BIN
  return {
    neovim_version = vim.version(),
    system = host.sysname,
    architecture = host.machine,
    config_dir = vim.fn.stdpath('config'),
    data_dir = data_dir,
    tools = tools,
    plugins = plugins,
    test_bin = test_bin and test_bin ~= '' and executable(test_bin) or vim.NIL,
    test_filter = vim.env.NVIM_TEST_FILTER or '',
  }
end

local function context()
  return { snapshot = snapshot(), environment = environment() }
end

local function check()
  if not uv.fs_stat(latest) then
    print('没有已完成的测试报告')
    return 2
  end
  local ok, current_report = pcall(function()
    local report = vim.json.decode(read(latest))
    if type(report) == 'table' and report.schema_version == schema_version and report.reusable and vim.deep_equal(report.context, context()) then
      return report
    end
  end)
  if not ok or not current_report then
    print('测试报告与当前代码或环境不匹配: ' .. latest)
    return 2
  end
  local counts = current_report.counts
  print(('现有结果: %d 通过, %d 失败, %d 跳过, %d 部分跳过'):format(counts.passed, counts.failed, counts.skipped, counts.partial_skips))
  print(latest)
  return counts.failed > 0 and 1 or 0
end

local function publish(report)
  local pending = vim.fs.joinpath(run_dir, 'latest.tmp')
  write_json(pending, report)
  assert(uv.fs_rename(pending, latest))
  assert(vim.fn.writefile({}, vim.fs.joinpath(run_dir, '.published')) == 0)

  -- Take the list of already published runs before reading the current pointer.
  -- A run publishes once, so a listed run that is no longer current can be removed safely.
  local completed = {}
  for name, kind in vim.fs.dir(results_dir) do
    if kind == 'directory' and name:match('^run%.%w+$') then
      local path = vim.fs.joinpath(results_dir, name)
      if uv.fs_stat(vim.fs.joinpath(path, '.published')) or uv.fs_stat(vim.fs.joinpath(path, 'report.json')) then
        completed[#completed + 1] = name
      end
    end
  end
  local current = vim.json.decode(read(latest)).run_id
  for _, name in ipairs(completed) do
    if name ~= current then
      local path = vim.fs.joinpath(results_dir, name)
      if vim.fn.delete(path, 'rf') ~= 0 and uv.fs_stat(path) then
        io.stderr:write('无法清理旧测试结果: ' .. path .. '\n')
      end
    end
  end
end

local function finish()
  local start = vim.json.decode(read(vim.fs.joinpath(run_dir, 'start.json')))
  local run_id = vim.fs.basename(run_dir)
  local by_name = {}
  local counts = { passed = 0, failed = 0, skipped = 0, partial_skips = 0 }
  for _, line in ipairs(vim.fn.readfile(vim.fs.joinpath(run_dir, 'outcomes'))) do
    local exit_code, seconds, name = line:match('^(%d+)\t(%d+)\t(.+)$')
    assert(name and not by_name[name], '无效或重复的测试结果: ' .. line)
    local log = vim.fs.joinpath(run_id, name .. '.log')
    local skips_file = vim.fs.joinpath(results_dir, log .. '.skips')
    local skips = uv.fs_stat(skips_file) and vim.fn.readfile(skips_file) or nil
    exit_code = tonumber(exit_code)
    local status = exit_code == 0 and 'passed' or (exit_code == 77 and skips and 'skipped' or 'failed')
    counts[status] = counts[status] + 1
    if skips and status == 'passed' then
      counts.partial_skips = counts.partial_skips + 1
    end
    by_name[name] = { path = name, status = status, exit_code = exit_code, elapsed_seconds = tonumber(seconds), log = log, skips = skips }
  end

  local specs = {}
  for _, path in ipairs(vim.fn.readfile(vim.fs.joinpath(run_dir, 'specs'))) do
    local name = assert(vim.fs.relpath(tests_dir, path))
    specs[#specs + 1] = assert(by_name[name], '缺少测试结果: ' .. name)
    by_name[name] = nil
  end
  assert(not next(by_name), '报告含有未计划的测试结果')

  local found_context, final_context = pcall(context)
  local unchanged = found_context and vim.deep_equal(start, final_context)
  local report = {
    schema_version = schema_version,
    run_id = run_id,
    completed_at = os.date('!%Y-%m-%dT%H:%M:%SZ'),
    elapsed_seconds = tonumber(arg[5]),
    jobs = tonumber(arg[4]),
    context = start,
    context_unchanged = unchanged,
    reusable = unchanged and start.environment.test_filter == '',
    counts = counts,
    specs = specs,
  }
  publish(report)
  print('测试报告: ' .. latest)
  return counts.failed > 0 and 1 or 0
end

if action == 'start' then
  write_json(vim.fs.joinpath(run_dir, 'start.json'), context())
elseif action == 'finish' then
  os.exit(finish())
elseif action == 'check' then
  os.exit(check())
else
  error('未知的报告命令: ' .. tostring(action))
end
