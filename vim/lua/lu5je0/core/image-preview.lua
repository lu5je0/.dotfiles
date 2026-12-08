local M = {}

local function uint32(data, offset)
  local a, b, c, d = data:byte(offset, offset + 3)
  return ((a * 256 + b) * 256 + c) * 256 + d
end

local function place(win, png)
  assert(#png >= 24 and png:sub(1, 8) == '\137PNG\r\n\26\n', 'Invalid PNG data')
  local width, height = uint32(png, 17), uint32(png, 21)
  local cols, rows = vim.api.nvim_win_get_width(win), vim.api.nvim_win_get_height(win)
  local pos = vim.fn.screenpos(win, 1, 1)
  local opts = { row = pos.row, col = pos.col, zindex = 101 }
  -- Estimate the cell aspect for centering. Passing just the limiting dimension
  -- lets the terminal preserve the actual image aspect ratio.
  local cell_ratio = 2 * width / height
  if cols / rows > cell_ratio then
    opts.height = rows
    opts.col = opts.col + math.floor((cols - rows * cell_ratio) / 2)
  else
    opts.width = cols
    opts.row = opts.row + math.floor((rows - cols / cell_ratio) / 2)
  end
  return vim.ui.img.set(png, opts)
end

function M.supports(path)
  local ext = path:sub(-5):match('%.([^./]+)$')
  ext = ext and ext:lower()
  return ext == 'png' or ext == 'jpg' or ext == 'jpeg' or ext == 'ico'
end

local function convert(path, size, done)
  local cmd
  if vim.fn.executable('magick') == 1 then
    -- ICO files can contain several sizes. The terminal expects one PNG.
    local input = path:sub(-4):lower() == '.ico' and (path .. '[0]') or path
    cmd = { 'magick', input, '-auto-orient', '-thumbnail', size, '-strip', 'png:-' }
  elseif path:lower():sub(-4) == '.png' then
    cmd = { 'cat', path }
  else
    done(nil, 'ImageMagick (magick) is required to decode JPEG or ICO')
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
    local size = ('%dx%d>'):format(vim.api.nvim_win_get_width(win) * 12, vim.api.nvim_win_get_height(win) * 24)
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
