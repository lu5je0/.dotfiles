local M = {}
local api = vim.api
local kitty = require('lu5je0.ext.document-preview.kitty')
local server = vim.fs.joinpath(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, 'S').source:sub(2))), 'server.cjs')
local sessions = {}
local group
local ssh_jumps

local function notify(message)
  vim.notify(message, vim.log.levels.ERROR, { title = 'Document Preview' })
end

local function stop(buf)
  local session = sessions[buf]
  if not session then
    return
  end
  sessions[buf] = nil
  api.nvim_clear_autocmds { group = group, buffer = buf }
  if session.split then
    session.split.close()
  end
  pcall(vim.fn.chanclose, session.job, 'stdin')
end

local function stop_all()
  for buf in pairs(sessions) do
    stop(buf)
  end
end

local function sync_scroll(win)
  local buf = api.nvim_win_get_buf(win)
  local session = sessions[buf]
  if not session then
    return
  end

  local line = vim.fn.line('w0', win)
  local center = (line + vim.fn.line('w$', win)) / 2
  local last = api.nvim_buf_line_count(buf)
  local bottom = last > 1 and api.nvim_win_get_cursor(win)[1] == last
  local view = session.view
  if not view or line ~= view.topline or center ~= view.center or bottom ~= view.bottom then
    session.view = { topline = line, center = center, bottom = bottom }
    pcall(vim.fn.chansend, session.job, vim.json.encode(session.view) .. '\n')
    if session.split then
      session.split.refresh()
    end
  end
end

local function open_browser(session)
  if session.connection then
    session.external = true
    kitty.open(session.url, session.connection, 'browser')
    return
  end

  local ok, result, err = pcall(vim.ui.open, session.url)
  if not ok or err then
    notify(ok and err or result)
  else
    session.external = true
  end
end

local function open_terminal(session, fallback)
  if sessions[session.buf] ~= session then
    return
  end
  if session.connection then
    session.external = true
    kitty.open(session.url, session.connection, 'terminal', fallback)
    return
  end
  if vim.fn.executable('terminal-browser') == 0 or (fallback and vim.fn.has('ttyout') == 0) then
    if fallback then
      open_browser(session)
    else
      notify('找不到 terminal-browser')
    end
    return
  end

  local function failed(message)
    if sessions[session.buf] ~= session then
      return
    end
    if fallback then
      open_browser(session)
    else
      notify(message)
    end
  end

  local ok, result = pcall(
    vim.system,
    { 'terminal-browser', 'open', session.url, '--split', 'right' },
    { text = true },
    vim.schedule_wrap(function(output)
      if output.code ~= 0 then
        local detail = vim.trim(output.stderr or '')
        failed(detail ~= '' and detail or 'terminal-browser 启动失败')
      end
    end)
  )
  if ok then
    session.external = true
  else
    failed(tostring(result))
  end
end

local function open_split(session, fallback)
  if session.split then
    return
  end
  local split = require('lu5je0.ext.document-preview.split')
  local browser, err = split.browser()
  if not browser then
    if fallback then
      open_terminal(session, true)
    else
      notify(err)
    end
    return
  end

  local function on_close(failure)
    session.split = nil
    if sessions[session.buf] ~= session then
      return
    end
    if failure and fallback then
      open_terminal(session, true)
      return
    end
    if failure then
      notify(failure)
    end
    if not session.external then
      stop(session.buf)
    end
  end

  local ok, handle, failure = pcall(split.open, session.url, browser, function()
    return { revision = session.published, view = session.view }
  end, on_close)
  if ok and handle then
    session.split = handle
  else
    on_close(ok and failure or tostring(handle))
  end
end

local function open_page(session)
  if not (session.url and session.published and session.opener) then
    return
  end

  local opener = session.opener
  session.opener = nil
  api.nvim_echo({ { 'Document Preview ' .. session.url } }, true, {})
  if opener == 'browser' then
    open_browser(session)
  elseif opener == 'terminal' then
    open_terminal(session, false)
  else
    open_split(session, opener == 'auto')
  end
end

local function publish(buf, session)
  session.revision = session.revision + 1
  local revision = session.revision
  vim.defer_fn(function()
    if sessions[buf] ~= session or revision ~= session.revision or not api.nvim_buf_is_loaded(buf) then
      return
    end

    local name = api.nvim_buf_get_name(buf)
    local source_dir = name == '' and vim.fn.getcwd() or vim.fs.dirname(name)
    local data = vim.json.encode {
      revision = revision,
      title = name == '' and 'Document Preview' or vim.fs.basename(name),
      root = source_dir,
      source = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), '\n'),
      filetype = vim.bo[buf].filetype,
    }
    local ok, sent = pcall(vim.fn.chansend, session.job, data .. '\n')
    if not ok or sent == 0 then
      stop(buf)
      notify('无法更新预览服务器')
      return
    end
    session.published = revision
    open_page(session)
    if session.split then
      session.split.refresh()
    end
  end, 120)
end

local function start(buf, opener)
  if vim.bo[buf].filetype ~= 'markdown' and vim.bo[buf].filetype ~= 'plantuml' then
    notify('当前缓冲区不是 Markdown 或 PlantUML')
    return
  end
  if vim.fn.executable('node') == 0 then
    notify('找不到 node，无法启动预览服务器')
    return
  end
  local connection = kitty.connection(ssh_jumps)
  local session = sessions[buf]
  if session then
    session.opener = opener
    session.connection = connection
    sync_scroll(api.nvim_get_current_win())
    open_page(session)
    return
  end

  session = { buf = buf, opener = opener, connection = connection, revision = 0 }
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
      local win = api.nvim_get_current_win()
      if api.nvim_win_get_buf(win) == buf then
        sync_scroll(win)
      end
      publish(buf, session)
    end,
  })
  api.nvim_create_autocmd('BufUnload', {
    group = group,
    buffer = buf,
    callback = function()
      stop(buf)
    end,
  })
  publish(buf, session)
end

function M.setup(opts)
  ssh_jumps = opts and opts.ssh_jumps or {}
  group = api.nvim_create_augroup('DocumentPreview', { clear = true })
  api.nvim_create_autocmd('VimLeavePre', {
    group = group,
    callback = stop_all,
  })
  api.nvim_create_autocmd({ 'WinScrolled', 'WinEnter', 'BufWinEnter', 'CursorMoved', 'CursorMovedI' }, {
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
  local modes = { 'split', 'terminal', 'browser' }
  local function command_mode(args)
    if args.args == '' then
      return args.bang and 'terminal' or 'auto'
    end
    if vim.tbl_contains(modes, args.args) then
      return args.args
    end
    notify('预览方式应为 split、terminal 或 browser')
  end
  local function complete(lead)
    return vim.tbl_filter(function(mode)
      return vim.startswith(mode, lead)
    end, modes)
  end

  api.nvim_create_user_command('DocumentPreview', function(args)
    local mode = command_mode(args)
    if mode then
      start(api.nvim_get_current_buf(), mode)
    end
  end, { bang = true, nargs = '?', complete = complete, desc = '打开文档预览' })
  api.nvim_create_user_command('DocumentPreviewSplit', function()
    start(api.nvim_get_current_buf(), 'split')
  end, { desc = '在 Neovim 分屏中打开预览' })
  api.nvim_create_user_command('DocumentPreviewStop', stop_all, { desc = '停止文档预览' })
  api.nvim_create_user_command('DocumentPreviewToggle', function(args)
    local mode = command_mode(args)
    if not mode then
      return
    end
    local buf = api.nvim_get_current_buf()
    if sessions[buf] then
      stop(buf)
    else
      start(buf, mode)
    end
  end, { bang = true, nargs = '?', complete = complete, desc = '切换文档预览' })
end

return M
