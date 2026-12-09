local M = {}
local api = vim.api
local kitty = require('lu5je0.ext.markdown-preview.kitty')
local server = vim.fs.joinpath(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, 'S').source:sub(2))), 'server.cjs')
local command = { 'cmark-gfm', '--sourcepos', '--validate-utf8', '-e', 'table', '-e', 'strikethrough', '-e', 'autolink', '-e', 'tasklist', '-e', 'footnotes' }
local sessions = {}
local group
local ssh_jumps

local function notify(message)
  vim.notify(message, vim.log.levels.ERROR, { title = 'Markdown Preview' })
end

local function stop(buf)
  local session = sessions[buf]
  if not session then
    return
  end
  sessions[buf] = nil
  api.nvim_clear_autocmds { group = group, buffer = buf }
  pcall(vim.fn.chanclose, session.job, 'stdin')
end

local function stop_all()
  for buf in pairs(sessions) do
    stop(buf)
  end
end

local function sync_scroll(win)
  local session = sessions[api.nvim_win_get_buf(win)]
  if not session then
    return
  end

  local line = vim.fn.line('w0', win)
  if line ~= session.topline then
    session.topline = line
    pcall(vim.fn.chansend, session.job, ('{"topline":%d}\n'):format(line))
  end
end

local function open_page(session)
  if not (session.url and session.rendered and session.opener) then
    return
  end

  local opener = session.opener
  session.opener = nil
  api.nvim_echo({ { 'Markdown Preview ' .. session.url } }, true, {})
  if session.connection then
    kitty.open(session.url, session.connection)
  elseif opener == 'terminal' then
    vim.system(
      { 'terminal-browser', 'open', session.url, '--split', 'right' },
      { text = true },
      vim.schedule_wrap(function(result)
        if result.code ~= 0 then
          notify(vim.trim(result.stderr) ~= '' and vim.trim(result.stderr) or 'terminal-browser 启动失败')
        end
      end)
    )
  else
    local _, err = vim.ui.open(session.url)
    if err then
      notify(err)
    end
  end
end

local function render(buf, session)
  session.revision = session.revision + 1
  local revision = session.revision
  vim.defer_fn(function()
    if sessions[buf] ~= session or revision ~= session.revision or not api.nvim_buf_is_loaded(buf) then
      return
    end

    local name = api.nvim_buf_get_name(buf)
    local source_dir = name == '' and vim.fn.getcwd() or vim.fs.dirname(name)
    local content = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), '\n') .. '\n'
    vim.system(
      command,
      { stdin = content, text = true },
      vim.schedule_wrap(function(result)
        if sessions[buf] ~= session or revision ~= session.revision then
          return
        end

        local ok, err = pcall(function()
          assert(result.code == 0, 'cmark-gfm 渲染失败 ' .. vim.trim(result.stderr))
          local data = vim.json.encode {
            revision = revision,
            title = name == '' and 'Markdown Preview' or vim.fs.basename(name),
            root = source_dir,
            html = result.stdout,
          }
          assert(vim.fn.chansend(session.job, data .. '\n') > 0, '无法更新预览服务器')
        end)
        if not ok then
          if not session.rendered then
            stop(buf)
          end
          notify(tostring(err))
          return
        end

        session.rendered = true
        open_page(session)
      end)
    )
  end, 120)
end

local function start(buf, terminal)
  if vim.bo[buf].filetype ~= 'markdown' then
    notify('当前缓冲区不是 Markdown')
    return
  end
  if vim.fn.executable(command[1]) == 0 then
    notify('找不到 cmark-gfm，请安装后重试')
    return
  end
  if vim.fn.executable('node') == 0 then
    notify('找不到 node，无法启动预览服务器')
    return
  end
  local connection = kitty.connection(ssh_jumps)
  if terminal and not connection and vim.fn.executable('terminal-browser') == 0 then
    notify('找不到 terminal-browser，可以用 :MarkdownPreview 打开系统浏览器')
    return
  end

  local opener = terminal and 'terminal' or 'browser'
  local session = sessions[buf]
  if session then
    session.opener = opener
    session.connection = connection
    sync_scroll(api.nvim_get_current_win())
    open_page(session)
    return
  end

  session = { opener = opener, connection = connection, revision = 0 }
  local stdout, stderr = '', ''
  local job = vim.fn.jobstart({ 'node', server }, {
    on_stdout = function(_, lines)
      if sessions[buf] == session and not session.url then
        stdout = stdout .. table.concat(lines, '\n')
        session.url = stdout:match('^(http://127%.0%.0%.1:%d+/%x+/)\n')
        open_page(session)
      end
    end,
    stderr_buffered = true,
    on_stderr = function(_, lines)
      stderr = vim.trim(table.concat(lines, '\n'))
    end,
    on_exit = function(_, code)
      if sessions[buf] == session then
        stop(buf)
        notify(stderr ~= '' and stderr or ('预览服务器已退出（状态 %d）'):format(code))
      end
    end,
  })
  if job <= 0 then
    notify('无法启动 Markdown 预览服务器')
    return
  end

  session.job = job
  sessions[buf] = session
  sync_scroll(api.nvim_get_current_win())
  api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI', 'TextChangedP', 'BufFilePost' }, {
    group = group,
    buffer = buf,
    callback = function()
      render(buf, session)
    end,
  })
  api.nvim_create_autocmd('BufUnload', {
    group = group,
    buffer = buf,
    callback = function()
      stop(buf)
    end,
  })
  render(buf, session)
end

function M.setup(opts)
  ssh_jumps = opts and opts.ssh_jumps or {}
  group = api.nvim_create_augroup('MarkdownPreview', { clear = true })
  api.nvim_create_autocmd('VimLeavePre', {
    group = group,
    callback = stop_all,
  })
  api.nvim_create_autocmd({ 'WinScrolled', 'WinEnter', 'BufWinEnter' }, {
    group = group,
    callback = function(event)
      local win = api.nvim_get_current_win()
      if event.event == 'WinScrolled' and not vim.v.event[tostring(win)] then
        win = tonumber(event.match) or win
      end
      if api.nvim_win_is_valid(win) then
        sync_scroll(win)
      end
    end,
  })
  api.nvim_create_user_command('MarkdownPreview', function(args)
    start(api.nvim_get_current_buf(), args.bang)
  end, { bang = true, desc = '打开 Markdown 预览' })
  api.nvim_create_user_command('MarkdownPreviewStop', stop_all, { desc = '停止 Markdown 预览' })
  api.nvim_create_user_command('MarkdownPreviewToggle', function(args)
    local buf = api.nvim_get_current_buf()
    if sessions[buf] then
      stop(buf)
    else
      start(buf, args.bang)
    end
  end, { bang = true, desc = '切换 Markdown 预览' })
end

return M
