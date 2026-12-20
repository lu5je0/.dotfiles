local model = require('lu5je0.ext.sidebar.sources.files.fs-edit.model')
local render = require('lu5je0.ext.sidebar.sources.files.fs-edit.render')
local window = require('lu5je0.ext.sidebar.window')

local M = {}

function M.lines(session)
  return vim.api.nvim_buf_get_lines(session.buf, 0, -1, false)
end

function M.reconcile(session)
  return model.reconcile(session, M.lines(session))
end

function M.refresh(session)
  return render.refresh(session, session.buf)
end

function M.create(session)
  local root_dir = session.root_dir
  local lines = model.render_all(session)
  local buf = vim.api.nvim_create_buf(true, false)
  session.buf = buf
  vim.api.nvim_buf_set_name(buf, 'fs-edit://' .. root_dir)
  vim.bo[buf].buftype = 'acwrite'
  vim.bo[buf].filetype = 'fs_edit'
  vim.bo[buf].bufhidden = 'hide'
  vim.bo[buf].swapfile = false
  vim.bo[buf].expandtab = true
  vim.bo[buf].shiftwidth = 2
  vim.b[buf].winbar_display = {
    name = (vim.fs.basename(root_dir) ~= '' and vim.fs.basename(root_dir) or root_dir) .. '/',
    icon = '',
    icon_hl = 'Directory',
  }

  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  M.refresh(session)
  vim.bo[buf].modified = false
end

function M.conceal_ids()
  vim.cmd([[syn match FsEditStoreID /^\s*\zs[\/+-]\d\+\s/ conceal]])
end

local function configure_window(win)
  vim.wo[win].concealcursor = 'nvic'
  vim.wo[win].conceallevel = 3
end

function M.show(session, opts, fresh)
  if not (opts.replace or opts.inplace) then
    local target, cancelled = window.get_target_win()
    if cancelled then
      return false
    end
    if target then
      vim.api.nvim_set_current_win(target)
    else
      vim.cmd('belowright vsplit')
    end
  end

  local old = vim.api.nvim_get_current_buf()
  vim.api.nvim_win_set_buf(0, session.buf)
  if fresh and opts.replace and old ~= session.buf and vim.api.nvim_buf_is_valid(old) and not vim.bo[old].modified then
    pcall(vim.api.nvim_buf_delete, old, {})
  end
  session.win = vim.api.nvim_get_current_win()
  configure_window(session.win)
  vim.wo[session.win].number = true
  vim.wo[session.win].signcolumn = 'yes:1'
  M.conceal_ids()
  return true
end

function M.attach(session)
  local buf = session.buf
  vim.api.nvim_create_autocmd('BufWinEnter', {
    buffer = buf,
    callback = function()
      configure_window(vim.api.nvim_get_current_win())
    end,
  })

  local refresh_pending = false
  vim.api.nvim_buf_attach(buf, false, {
    on_lines = function()
      if refresh_pending then
        return
      end
      refresh_pending = true
      vim.schedule(function()
        refresh_pending = false
        if vim.api.nvim_buf_is_valid(buf) then
          M.refresh(session)
        end
      end)
    end,
  })
end

function M.close(session, force)
  local buf = session.buf
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if not force and vim.bo[buf].modified then
    local choice = vim.fn.confirm('Discard unsaved changes?', '&Yes\n&No', 2)
    if choice ~= 1 then
      return
    end
  end
  vim.bo[buf].modified = false
  require('lu5je0.ext.winbar.actions').bdelete_safe(buf)
end

return M
