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

function M.cell_size()
  if winsize_request then
    -- The TUI may inherit the terminal streams without a controlling /dev/tty.
    for _, fd in ipairs({ 1, 2, 0 }) do
      local w, h = measure_cells(fd)
      if w then return w, h, true end
    end
    local tty = vim.uv.fs_open('/dev/tty', 'r', 0)
    if tty then
      local w, h = measure_cells(tty)
      vim.uv.fs_close(tty)
      if w then return w, h, true end
    end
  end
  return 9, 18, false -- Some terminals do not report pixel dimensions.
end

local function png_size(png)
  if png and #png >= 24 and png:sub(1, 8) == '\137PNG\r\n\26\n' then
    return uint32(png, 17), uint32(png, 21)
  end
end

local function place(win, png, original_edge)
  local width, height = png_size(png)
  assert(width and width > 0 and height > 0, 'Invalid PNG data')
  local cols, rows = vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_height(win)
  local pos = vim.fn.screenpos(win, 1, 1)
  local opts = { row = pos.row, col = pos.col, zindex = 101 }
  local cell_width, cell_height = M.cell_size()
  local image_cols, image_rows = width / cell_width, height / cell_height
  local native_scale = original_edge and original_edge / math.max(width, height) or 1
  local scale = math.min(native_scale, cols / image_cols, rows / image_rows)
  -- Use one dimension to preserve the aspect ratio of the terminal placement.
  if scale ~= 1 then
    if cols / image_cols <= rows / image_rows then
      opts.width = math.max(1, math.floor(image_cols * scale + 0.5))
    else
      opts.height = math.max(1, math.floor(image_rows * scale + 0.5))
    end
  end
  opts.col = opts.col + math.floor((cols - image_cols * scale) / 2 + 0.5)
  opts.row = opts.row + math.floor((rows - image_rows * scale) / 2 + 0.5)
  return vim.ui.img.set(png, opts)
end

local preview_formats = {
  png = true, jpg = true, jpeg = true, svg = true, ico = true, gif = true, bmp = true, webp = true,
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

local max_original_bytes = 1024 * 1024
local remote_png_bytes = 8 * 1024 * 1024
local remote_thumbnail_edge = 640
local max_cache_bytes = 16 * 1024 * 1024
local max_cache_entries = 24
local magick_required = 'ImageMagick (magick) is required to preview this image'
local thumbnails, cache_bytes = {}, 0

local function remote_png_edge(path, stat)
  if not (vim.env.SSH_CONNECTION and stat and stat.size > remote_png_bytes and extension(path) == 'png') then return end
  local fd = vim.uv.fs_open(path, 'r', 0)
  if not fd then return end
  local header = vim.uv.fs_read(fd, 24, 0)
  vim.uv.fs_close(fd)
  local width, height = png_size(header)
  local edge = width and math.max(width, height)
  if edge and edge > remote_thumbnail_edge then return edge end
end

local function cache_key(path, size, stat)
  if not stat then return end
  return table.concat({ path, size, stat.dev, stat.ino, stat.size, stat.mtime.sec, stat.mtime.nsec,
    stat.ctime.sec, stat.ctime.nsec }, '\0')
end

local function cached_thumbnail(key)
  for i, thumbnail in ipairs(thumbnails) do
    if thumbnail.key == key then
      table.remove(thumbnails, i)
      thumbnails[#thumbnails + 1] = thumbnail
      return thumbnail.png
    end
  end
end

local function cache_thumbnail(key, png)
  -- The same thumbnail may finish in more than one preview window.
  if #png > max_cache_bytes or cached_thumbnail(key) then return end
  while cache_bytes + #png > max_cache_bytes or #thumbnails >= max_cache_entries do
    cache_bytes = cache_bytes - #table.remove(thumbnails, 1).png
  end
  thumbnails[#thumbnails + 1] = { key = key, png = png }
  cache_bytes = cache_bytes + #png
end

local function convert(path, size, stat, done)
  local cmd
  local has_magick = vim.fn.executable('magick') == 1
  if has_magick then
    -- A multi-frame file or document needs a single PNG for the terminal.
    local ext = extension(path)
    local input = path
    if ext ~= 'png' and ext ~= 'jpg' and ext ~= 'jpeg' and ext ~= 'svg' then input = path .. '[0]' end
    cmd = { 'magick', input, '-auto-orient', '-thumbnail', size, '-strip',
      '-depth', '8', '-define', 'png:compression-level=3', 'png:-' }
  elseif extension(path) == 'png' and stat and stat.size <= max_original_bytes then
    cmd = { 'head', '-c', tostring(max_original_bytes + 1), path }
  else
    done(nil, magick_required)
    return
  end
  return vim.system(cmd, {}, vim.schedule_wrap(function(result)
    if result.code ~= 0 then
      done(nil, result.stderr ~= '' and result.stderr or 'Image conversion failed')
    elseif not has_magick and #result.stdout > max_original_bytes then
      done(nil, magick_required)
    else
      done(result.stdout, nil, has_magick)
    end
  end))
end

function M.new(win, buf)
  local entries = {}
  local selected, image_id, after_display
  local function display(entry, err)
    if not vim.api.nvim_win_is_valid(win) then return end
    if not err then
      local ok, result = pcall(place, win, entry.png, entry.original_edge)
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
    after_display = nil
    for path, entry in pairs(entries) do discard(path, entry) end
  end

  local function update(current, neighbors, defer_neighbors)
    after_display = nil
    local cell_width, cell_height = M.cell_size()
    local width = math.max(1, math.floor(vim.api.nvim_win_get_width(win) * cell_width))
    local height = math.max(1, math.floor(vim.api.nvim_win_get_height(win) * cell_height))
    local wanted = {}
    local function load(path)
      wanted[path] = true
      local stat = vim.uv.fs_stat(path)
      local original_edge = remote_png_edge(path, stat)
      local size = original_edge and ('%dx%d>'):format(math.min(width, remote_thumbnail_edge), math.min(height, remote_thumbnail_edge))
        or ('%dx%d>'):format(width, height)
      local key = cache_key(path, size, stat)
      local entry = entries[path]
      if entry and (not key or entry.key ~= key) then
        discard(path, entry)
        entry = nil
      end
      if not entry then
        entry = { key = key, png = cached_thumbnail(key), original_edge = original_edge }
        entries[path] = entry
        if not entry.png then
          entry.job = convert(path, size, stat, function(png, err, converted)
            if entries[path] ~= entry then return end
            entry.job, entry.png, entry.err = nil, png, err
            if key and png and converted then cache_thumbnail(key, png) end
            if selected == entry then
              display(entry, err)
              if png and after_display then
                local preload = after_display
                after_display = nil
                preload()
              end
            end
          end)
        end
      end
      return entry
    end

    local next_entry = current and load(current)
    local changed = selected ~= next_entry
    if changed then
      if image_id then vim.ui.img.del(image_id) end
      selected, image_id = next_entry, nil
    end
    if selected and (selected.err or changed and selected.png) then display(selected, selected.err) end
    local function preload_neighbors()
      for _, path in ipairs(neighbors or {}) do load(path) end
    end
    if not defer_neighbors then
      preload_neighbors()
    elseif selected and selected.original_edge then
      -- Give the requested preview all the converter time before warming the next row.
      if selected.png then
        preload_neighbors()
      elseif selected.job then
        after_display = preload_neighbors
      end
    end
    for path, entry in pairs(entries) do
      if not wanted[path] then discard(path, entry) end
    end
  end

  return { update = update, clear = clear }
end

return M
