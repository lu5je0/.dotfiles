local M = {}
local executable = vim.fn.executable
local png_header = '\137PNG\r\n\26\n'
local image_types = { 'image/png', 'image/jpeg', 'image/webp', 'image/gif', 'image/bmp', 'image/tiff' }

local function pick_image(types)
  local offered = {}
  for mime in types:gmatch('%S+') do
    offered[mime] = true
  end
  for _, mime in ipairs(image_types) do
    if offered[mime] then
      return mime
    end
  end
end

local function run(args, done)
  local ok, err = pcall(
    vim.system,
    args,
    { timeout = 10000 },
    vim.schedule_wrap(function(result)
      if result.code == 0 then
        done(result.stdout or '')
      else
        local detail = vim.trim(result.stderr or '')
        done(nil, detail ~= '' and detail or (args[1] .. ' 读取剪贴板失败'))
      end
    end)
  )
  if not ok then
    done(nil, tostring(err))
  end
end

local function terminal_request(sequence, opts, response)
  if vim.env.TMUX then
    sequence = '\27Ptmux;' .. sequence:gsub('\27', '\27\27') .. '\27\\'
  end
  vim.tty.request(sequence, opts, response)
end

local function read_osc52(done)
  terminal_request('\27]52;c;?\27\\', {
    timeout = 10000,
    on_timeout = function()
      done(nil, nil, '终端剪贴板读取超时')
    end,
  }, function(response)
    local data = response:match('^\27%]52;[^;]*;([A-Za-z0-9+/=]*)')
    if not data then
      return
    end
    local ok, text = pcall(vim.base64.decode, data)
    vim.schedule(function()
      if ok then
        done(text, 'text/plain')
      else
        done(nil, nil, '终端返回了无效的剪贴板数据')
      end
    end)
    return true
  end)
end

local function kitty_request(mime, done)
  local chunks = {}
  local function complete(data, err)
    vim.schedule(function()
      done(data, err)
    end)
    return true
  end
  terminal_request('\27]5522;type=read;' .. vim.base64.encode(mime) .. '\27\\', {
    timeout = mime == '.' and 1500 or 30000,
    on_timeout = function()
      done(nil, 'Kitty 剪贴板读取超时', true)
    end,
  }, function(response)
    local status = response:match('^\27%]5522;type=read:status=(%u+)')
    if not status or status == 'OK' then
      return
    end
    if status == 'DONE' then
      return complete(table.concat(chunks))
    end
    if status ~= 'DATA' then
      return complete(nil, 'Kitty 剪贴板读取失败（' .. status .. '）')
    end
    local data = response:match('^\27%]5522;[^;]+;([A-Za-z0-9+/=]*)')
    local ok, chunk = pcall(vim.base64.decode, data)
    if not ok then
      return complete(nil, 'Kitty 返回了无效的剪贴板数据')
    end
    chunks[#chunks + 1] = chunk
  end)
end

local function read_kitty(done)
  kitty_request('.', function(types, err, timed_out)
    if timed_out then
      read_osc52(done)
    elseif not types then
      done(nil, nil, err)
    else
      local mime = pick_image(types) or 'text/plain'
      kitty_request(mime, function(data, failure)
        done(data, mime, failure)
      end)
    end
  end)
end

local function read_helper(done)
  if executable('p') == 1 then
    run({ 'p', '-f' }, function(data, err)
      local mime = data and data:sub(1, #png_header) == png_header and 'image/png' or 'text/plain'
      done(data, mime, err)
    end)
  elseif vim.fn.has('clipboard') == 1 then
    done(vim.fn.getreg('+'), 'text/plain')
  else
    done(nil, nil, '找不到可用的剪贴板后端')
  end
end

function M.read(done)
  if vim.fn.has('ttyout') == 1 and (vim.env.TERM == 'xterm-kitty' or vim.fn.has('kitty') == 1) then
    read_kitty(done)
    return
  end
  if vim.env.SSH_CLIENT or vim.env.SSH_CONNECTION or vim.env.SSH_TTY then
    if vim.fn.has('ttyout') == 1 then
      read_osc52(done)
    else
      done(nil, nil, 'SSH 剪贴板需要终端界面')
    end
    return
  end

  local list, fetch
  if vim.fn.has('wsl') == 0 and vim.env.WAYLAND_DISPLAY and executable('wl-paste') == 1 then
    list = { 'wl-paste', '--list-types' }
    fetch = function(mime)
      return { 'wl-paste', '--no-newline', '--type', mime }
    end
  elseif vim.fn.has('wsl') == 0 and vim.env.DISPLAY and executable('xclip') == 1 then
    list = { 'xclip', '-selection', 'clipboard', '-t', 'TARGETS', '-o' }
    fetch = function(mime)
      return { 'xclip', '-selection', 'clipboard', '-t', mime == 'text/plain' and 'UTF8_STRING' or mime, '-o' }
    end
  else
    read_helper(done)
    return
  end

  run(list, function(types)
    local mime = (types and pick_image(types)) or 'text/plain'
    run(fetch(mime), function(data, err)
      done(data, mime, err)
    end)
  end)
end

function M.as_png(data, mime, done)
  if mime == 'image/png' then
    if data:sub(1, #png_header) == png_header and data:sub(13, 16) == 'IHDR' then
      done(data)
    else
      done(nil, '剪贴板中的 PNG 数据无效')
    end
  elseif executable('magick') == 0 then
    done(nil, '转换 ' .. mime .. ' 需要 ImageMagick')
  else
    local format = mime:match('/(%w+)$')
    local ok, err = pcall(
      vim.system,
      { 'magick', format .. ':-[0]', 'png:-' },
      { stdin = data, timeout = 10000 },
      vim.schedule_wrap(function(result)
        local png = result.stdout or ''
        if result.code == 0 and png:sub(1, #png_header) == png_header then
          done(png)
        else
          done(nil, '剪贴板图片转换失败')
        end
      end)
    )
    if not ok then
      done(nil, tostring(err))
    end
  end
end

return M
