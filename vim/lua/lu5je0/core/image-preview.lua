local M = {}
local ffi = require('ffi')
local winsize_request = ({ Linux = 0x5413, OSX = 0x40087468, BSD = 0x40087468 })[ffi.os]
if winsize_request then
  ffi.cdef('int sidebar_tty_ioctl(int fd, unsigned long request, ...) __asm__("ioctl");')
end

local function uint32(data, offset)
  local a, b, c, d = data:byte(offset, offset + 3)
  return ((a * 256 + b) * 256 + c) * 256 + d
end

local function measure_cells(fd)
  -- struct winsize contains rows, columns, pixel width and pixel height.
  local size = ffi.new('unsigned short[4]')
  if ffi.C.sidebar_tty_ioctl(fd, winsize_request, size) == 0
      and size[0] > 0 and size[1] > 0 and size[2] > 0 and size[3] > 0 then
    return size[2] / size[1], size[3] / size[0]
  end
end

local function cell_size()
  if winsize_request then
    -- The TUI may inherit the terminal streams without a controlling /dev/tty.
    for _, fd in ipairs({ 1, 2, 0 }) do
      local w, h = measure_cells(fd)
      if w then return w, h end
    end
    local tty = vim.uv.fs_open('/dev/tty', 'r', 0)
    if tty then
      local w, h = measure_cells(tty)
      vim.uv.fs_close(tty)
      if w then return w, h end
    end
  end
  return 9, 18 -- Some terminals do not report pixel dimensions.
end

local function place(win, png)
  assert(#png >= 24 and png:sub(1, 8) == '\137PNG\r\n\26\n', 'Invalid PNG data')
  local width, height = uint32(png, 17), uint32(png, 21)
  local cols, rows = vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_height(win)
  local pos = vim.fn.screenpos(win, 1, 1)
  local opts = { row = pos.row, col = pos.col, zindex = 101 }
  local cell_width, cell_height = cell_size()
  local image_cols, image_rows = width / cell_width, height / cell_height
  local scale = math.min(1, cols / image_cols, rows / image_rows)
  -- Omit both dimensions for natural pixel size. For an oversized PNG
  -- (e.g. without ImageMagick), constrain only the limiting dimension.
  if scale < 1 then
    if cols / image_cols <= rows / image_rows then
      opts.width = cols
    else
      opts.height = rows
    end
  end
  opts.col = opts.col + math.floor((cols - image_cols * scale) / 2 + 0.5)
  opts.row = opts.row + math.floor((rows - image_rows * scale) / 2 + 0.5)
  return vim.ui.img.set(png, opts)
end

local preview_formats = {
  png = true, jpg = true, jpeg = true, ico = true, gif = true, bmp = true, webp = true,
  tiff = true, heic = true, avif = true, icns = true, pdf = true, mp4 = true, mov = true,
  avi = true, mkv = true, webm = true,
}

local function extension(path)
  local ext = path:sub(-5):match('%.([^./]+)$')
  return ext and ext:lower()
end

function M.supports(path)
  return preview_formats[extension(path)] == true
end

function M.can_preload(path)
  local ext = extension(path)
  return ext == 'png' or ext == 'jpg' or ext == 'jpeg' or ext == 'ico'
end

local function convert(path, size, done)
  local cmd
  if vim.fn.executable('magick') == 1 then
    -- A multi-frame file or document needs a single PNG for the terminal.
    local ext = extension(path)
    local input = path
    if ext ~= 'png' and ext ~= 'jpg' and ext ~= 'jpeg' then input = path .. '[0]' end
    cmd = { 'magick', input, '-auto-orient', '-thumbnail', size, '-strip', 'png:-' }
  elseif path:lower():sub(-4) == '.png' then
    cmd = { 'cat', path }
  else
    done(nil, 'ImageMagick (magick) is required to decode this file')
    return
  end
  return vim.system(cmd, {}, vim.schedule_wrap(function(result)
    if result.code == 0 then
      done(result.stdout)
    else
      done(nil, result.stderr ~= '' and result.stderr or 'Image conversion failed')
    end
  end))
end

function M.new(win, buf)
  local entries = {}
  local selected, image_id
  local function display(entry, err)
    if not vim.api.nvim_win_is_valid(win) then return end
    if not err then
      local ok, result = pcall(place, win, entry.png)
      if ok then
        image_id = result
        return
      end
      err = tostring(result)
    end
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'Image preview: ' .. err:gsub('[\r\n]+', ' ') })
    vim.bo[buf].modifiable = false
  end

  local function discard(path, entry)
    entries[path] = nil
    if entry == selected then
      if image_id then vim.ui.img.del(image_id) end
      selected, image_id = nil, nil
    end
    if entry.job and not entry.job:is_closing() then entry.job:kill('sigterm') end
  end

  local function clear()
    for path, entry in pairs(entries) do discard(path, entry) end
  end

  local function update(current, neighbors)
    local cell_width, cell_height = cell_size()
    local width = math.max(1, math.floor(vim.api.nvim_win_get_width(win) * cell_width))
    local height = math.max(1, math.floor(vim.api.nvim_win_get_height(win) * cell_height))
    local size = ('%dx%d>'):format(width, height)
    local wanted = {}
    local function load(path)
      wanted[path] = true
      local stat = vim.uv.fs_stat(path)
      local entry = entries[path]
      if entry and not (stat and stat.size == entry.bytes and stat.mtime.sec == entry.sec
          and stat.mtime.nsec == entry.nsec and size == entry.size) then
        discard(path, entry)
        entry = nil
      end
      if not entry then
        entry = { size = size, bytes = stat and stat.size, sec = stat and stat.mtime.sec, nsec = stat and stat.mtime.nsec }
        entries[path] = entry
        entry.job = convert(path, size, function(png, err)
          if entries[path] ~= entry then return end
          entry.job, entry.png, entry.err = nil, png, err
          if selected == entry then display(entry, err) end
        end)
      end
      return entry
    end

    local next_entry = current and load(current)
    if selected ~= next_entry then
      if image_id then vim.ui.img.del(image_id) end
      selected, image_id = next_entry, nil
      if selected and (selected.png or selected.err) then display(selected, selected.err) end
    end
    for _, path in ipairs(neighbors or {}) do load(path) end
    for path, entry in pairs(entries) do
      if not wanted[path] then discard(path, entry) end
    end
  end

  return { update = update, clear = clear }
end

return M
