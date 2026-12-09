local M = {}
local api = vim.api
local uv = vim.uv
local namespace = api.nvim_create_namespace('PasteImage')
local clipboard = require('lu5je0.ext.paste-image.clipboard')
local pending = false

local image_formats = {
  html = '<img src="%s" alt="%s">',
  tex = [[\includegraphics[width=\linewidth]{%s}]],
  css = 'background-image: url("%s");',
  js = 'const img = new Image(); img.src = "%s";',
  xml = '<image src="%s" />',
  php = '<?php echo "<img src=\\"%s\\">"; ?>',
  python = '# %s',
  java = '// %s',
  c = '// %s',
  cpp = '// %s',
  swift = '// %s',
  kotlin = '// %s',
  go = '// %s',
  typescript = '// %s',
  ruby = '# %s',
  vhdl = '-- %s',
  verilog = '// %s',
  systemverilog = '// %s',
  lua = '-- %s',
}

local function save_png(buf, cwd, png)
  local name = api.nvim_buf_get_name(buf)
  local directory = name == '' and cwd or vim.fs.dirname(name)
  local assets = vim.fs.joinpath(directory, 'assets', 'images')
  local created, err = pcall(vim.fn.mkdir, assets, 'p')
  if not created then
    return nil, tostring(err)
  end
  local stem = name == '' and 'image' or vim.fn.fnamemodify(name, ':t:r')
  local base = stem .. os.date('_%Y-%m-%d_%H-%M-%S')

  local index = 1
  while true do
    local filename = base .. (index > 1 and '_' .. index or '')
    local path = vim.fs.joinpath(assets, filename .. '.png')
    local fd, open_err, code = uv.fs_open(path, 'wx', 420)
    if fd then
      local written, write_err = uv.fs_write(fd, png, 0)
      local closed, close_err = uv.fs_close(fd)
      if written == #png and closed then
        return path, filename
      end
      uv.fs_unlink(path)
      return nil, write_err or close_err or 'PNG 未完整写入'
    end
    if code ~= 'EEXIST' then
      return nil, open_err
    end
    index = index + 1
  end
end

local function image_link(filetype, path, name)
  local url = vim.uri_encode(path):gsub('%(', '%%28'):gsub('%)', '%%29')
  return (image_formats[filetype] or '![](%s)'):format(url, vim.uri_encode(name))
end

local function paste(after)
  local function warn(message)
    vim.notify(message, vim.log.levels.WARN, { title = 'Pastify' })
  end
  if pending then
    warn('正在读取剪贴板')
    return
  end
  local buf, win = api.nvim_get_current_buf(), api.nvim_get_current_win()
  if not vim.bo[buf].modifiable then
    warn('当前缓冲区不可修改')
    return
  end

  local cursor = api.nvim_win_get_cursor(win)
  local row, col = cursor[1] - 1, cursor[2]
  if after then
    local line = api.nvim_get_current_line()
    col = col + #vim.fn.strcharpart(line:sub(col + 1), 0, 1, true)
  end
  local cwd = vim.fn.getcwd()
  local mark = api.nvim_buf_set_extmark(buf, namespace, row, col, {})
  pending = true

  local function finish(text, png, failure)
    pending = false
    if not api.nvim_buf_is_loaded(buf) then
      return
    end
    local target = api.nvim_buf_get_extmark_by_id(buf, namespace, mark, {})
    api.nvim_buf_del_extmark(buf, namespace, mark)
    if failure then
      warn(failure)
      return
    end
    if #target == 0 or not vim.bo[buf].modifiable then
      return
    end

    local path
    if png then
      local filename
      path, filename = save_png(buf, cwd, png)
      if not path then
        warn(filename or '保存图片失败')
        return
      end
      text = image_link(vim.bo[buf].filetype, path, filename)
    end

    local lines = vim.split(text, '\n', { plain = true })
    local at_row, at_col = unpack(target)
    local move = api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf and vim.deep_equal(api.nvim_win_get_cursor(win), cursor)
    local ok, err = pcall(api.nvim_buf_set_text, buf, at_row, at_col, at_row, at_col, lines)
    if not ok then
      if path then
        uv.fs_unlink(path)
      end
      warn(tostring(err))
    elseif move then
      local last_col = (#lines == 1 and at_col or 0) + #lines[#lines]
      api.nvim_win_set_cursor(win, { at_row + #lines, math.max(0, last_col - 1) })
    end
  end

  local ok, failure = pcall(clipboard.read, function(data, mime, err)
    if not data or data == '' then
      finish(nil, nil, err or '剪贴板为空')
    elseif vim.startswith(mime, 'image/') then
      clipboard.as_png(data, mime, function(png, failure)
        finish(nil, png, failure)
      end)
    elseif data:find('\0', 1, true) then
      finish(nil, nil, '剪贴板内容无法作为文本粘贴')
    else
      local text = data:gsub('\r\n', '\n')
      finish(text)
    end
  end)
  if not ok and pending then
    finish(nil, nil, tostring(failure))
  end
end

function M.setup()
  api.nvim_create_user_command('Pastify', function()
    paste(false)
  end, { range = true, desc = '在光标前粘贴剪贴板图片或文本' })
  api.nvim_create_user_command('PastifyAfter', function()
    paste(true)
  end, { range = true, desc = '在光标后粘贴剪贴板图片或文本' })
end

return M
