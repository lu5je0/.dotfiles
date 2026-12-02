local api = vim.api
local M = {}

local sessions = {}

function M.get(buf)
  return sessions[buf]
end

function M.start(panel, id, opts, on_exit)
  local buf = api.nvim_create_buf(false, false)
  local tab = {
    buf = buf,
    id = id,
    name = vim.fn.strtrans(opts.name or vim.fs.basename(vim.o.shell)),
    panel = panel,
  }
  vim.bo[buf].bufhidden = 'hide'
  vim.bo[buf].swapfile = false
  sessions[buf] = tab

  local cwd = vim.fn.getcwd()
  local dir = opts.dir == 'git_dir' and (vim.fs.root(cwd, '.git') or cwd) or (opts.dir and vim.fn.expand(opts.dir) or cwd)
  local on_closed = vim.schedule_wrap(function()
    on_exit(tab, true)
  end)
  local ok, job = pcall(api.nvim_buf_call, buf, function()
    return vim.fn.jobstart(panel.cmd or vim.o.shell, {
      term = true,
      cwd = dir,
      on_exit = on_closed,
    })
  end)
  if not ok or job <= 0 then
    sessions[buf] = nil
    api.nvim_buf_delete(buf, { force = true })
    vim.notify('启动终端失败：' .. tostring(job), vim.log.levels.ERROR)
    return
  end
  tab.job = job
  api.nvim_create_autocmd('BufUnload', {
    buffer = buf,
    once = true,
    callback = on_closed,
  })
  return tab
end

function M.unregister(tab)
  if sessions[tab.buf] ~= tab then
    return false
  end
  sessions[tab.buf] = nil
  return true
end

function M.destroy(tab, exited)
  if api.nvim_buf_is_valid(tab.buf) then
    if not exited then
      pcall(vim.fn.jobstop, tab.job)
    end
    api.nvim_buf_delete(tab.buf, { force = true })
  end
end

function M.send(tab, cmd)
  api.nvim_chan_send(tab.job, cmd .. '\r')
end

return M
