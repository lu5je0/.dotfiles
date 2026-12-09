local M = {}
local api = vim.api
local capture = vim.fs.joinpath(vim.fs.dirname(vim.fs.abspath(debug.getinfo(1, 'S').source:sub(2))), 'capture.cjs')

function M.browser()
  if vim.fn.has('ttyout') ~= 1 or not vim.ui.img or type(vim.ui.img.set) ~= 'function' then
    return nil, '图片分屏需要支持 vim.ui.img 的终端界面'
  end
  local configured = vim.g.document_preview_chromium
  local candidates = configured and { configured }
    or {
      'chromium',
      'chromium-browser',
      'google-chrome',
      'google-chrome-stable',
      '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    }
  for _, executable in ipairs(candidates) do
    if vim.fn.executable(executable) == 1 then
      local probe = vim.ui.img._supported
      if probe then
        local ok, supported = pcall(probe, { timeout = 500 })
        if ok and not supported then
          return nil, '当前终端未响应 Kitty 图形协议查询'
        end
      end
      return vim.fn.exepath(executable)
    end
  end
  return nil, '图片分屏需要 Chromium 或 Chrome，可用 g:document_preview_chromium 指定'
end

function M.open(url, browser, get_frame, on_close)
  local dir, err = vim.uv.fs_mkdtemp(vim.fn.tempname() .. '-XXXXXX')
  if not dir then
    return nil, err
  end
  local filename = vim.fs.joinpath(dir, 'frame.png')
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  local source = api.nvim_get_current_win()
  local opened, win = pcall(api.nvim_open_win, buf, false, { win = source, split = 'right' })
  if not opened then
    api.nvim_buf_delete(buf, { force = true })
    vim.fn.delete(dir, 'rf')
    return nil, tostring(win)
  end
  for name, value in pairs { number = false, relativenumber = false, signcolumn = 'no', foldcolumn = '0', statuscolumn = '', winbar = '' } do
    vim.wo[win][name] = value
  end

  local group = api.nvim_create_augroup('DocumentPreviewSplit' .. win, {})
  local job, image, active
  local generation = 0
  local closed = false
  local tab = api.nvim_win_get_tabpage(win)

  local function clear_image()
    if image then
      vim.ui.img.del(image)
      image = nil
    end
  end

  local function cleanup()
    if closed then
      return
    end
    closed = true
    clear_image()
    api.nvim_del_augroup_by_id(group)
    if job and job > 0 then
      pcall(vim.fn.chanclose, job, 'stdin')
    else
      vim.fn.delete(dir, 'rf')
    end
    return true
  end

  local function close(failure)
    if cleanup() then
      if api.nvim_win_is_valid(win) then
        pcall(api.nvim_win_close, win, true)
      end
      on_close(failure)
    end
  end

  local function visible()
    return not closed and api.nvim_win_is_valid(win) and api.nvim_get_current_tabpage() == tab
  end

  local function refresh()
    generation = generation + 1
    local id = generation
    vim.defer_fn(function()
      if id ~= generation or active or not visible() then
        return
      end
      local cell_width, cell_height, measured = require('lu5je0.core.image-preview').cell_size()
      local frame = get_frame()
      -- CSS sizing follows the cell grid. Device scale follows the terminal's pixel density.
      local css_cell_height = 18
      local css_cell_width = css_cell_height * cell_width / cell_height
      frame.width = math.max(1, math.floor(api.nvim_win_get_width(win) * css_cell_width + 0.5))
      frame.height = api.nvim_win_get_height(win) * css_cell_height
      frame.deviceScaleFactor = measured and cell_height / css_cell_height or 2
      active = id
      local ok, sent = pcall(vim.fn.chansend, job, vim.json.encode(frame) .. '\n')
      if not ok or sent == 0 then
        close('图片预览进程已退出')
      end
    end, 90)
  end

  local function completed(line)
    local frame = vim.json.decode(line)
    local id = active
    active = nil
    if not visible() then
      return
    end
    if id ~= generation then
      refresh()
      return
    end
    if frame.error then
      close(frame.error)
      return
    end
    local position = vim.fn.screenpos(win, 1, 1)
    local ok, result = pcall(function()
      return vim.ui.img.set(vim.fn.readblob(filename), {
        row = position.row,
        col = position.col,
        width = api.nvim_win_get_width(win),
        height = api.nvim_win_get_height(win),
        zindex = 101,
      })
    end)
    clear_image()
    if ok then
      image = result
    else
      close(tostring(result))
    end
  end

  local stdout = ''
  local args = { 'node', capture, browser, url, dir }
  vim.list_extend(args, vim.g.document_preview_chromium_args or {})
  job = vim.fn.jobstart(args, {
    on_stdout = function(_, lines)
      for index, line in ipairs(lines) do
        stdout = stdout .. line
        if index < #lines then
          if visible() and stdout ~= '' then
            completed(stdout)
          else
            active = nil
          end
          stdout = ''
        end
      end
    end,
    on_exit = function()
      vim.fn.delete(dir, 'rf')
      if not closed then
        close('图片预览进程已退出')
      end
    end,
  })
  if job <= 0 then
    cleanup()
    pcall(api.nvim_win_close, win, true)
    return nil, '无法启动图片预览进程'
  end

  api.nvim_create_autocmd('WinClosed', {
    group = group,
    pattern = tostring(win),
    callback = function()
      if cleanup() then
        on_close()
      end
    end,
  })
  api.nvim_create_autocmd({ 'WinResized', 'TabEnter' }, { group = group, callback = refresh })
  api.nvim_create_autocmd('TabLeave', { group = group, callback = clear_image })
  vim.keymap.set('n', 'q', function()
    close()
  end, { buffer = buf, silent = true })
  refresh()
  return { close = close, refresh = refresh }
end

return M
