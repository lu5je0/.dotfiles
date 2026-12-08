local M = {}
local image_preview = require('lu5je0.core.image-preview')
local preview_close_keys = { 'q', '<Esc>' }

M.current_popup = nil
M.current_popup_autocmd = nil
M.current_popup_winclosed_autocmd = nil

local function safe_del_autocmd(autocmd_id)
  if autocmd_id == nil then
    return
  end
  pcall(vim.api.nvim_del_autocmd, autocmd_id)
end

local function reset_popup_state()
  local popup = M.current_popup
  if popup and popup.images then popup.images.clear() end
  if popup and popup.keymap_buf then
    for _, key in ipairs(preview_close_keys) do
      pcall(vim.keymap.del, 'n', key, { buffer = popup.keymap_buf })
    end
  end
  M.current_popup = nil
end

local function get_popup_winid()
  local popup = M.current_popup
  if popup == nil then
    return nil
  end
  local winid = popup.winid
  if type(winid) ~= 'number' or winid <= 0 then
    return nil
  end
  if not vim.api.nvim_win_is_valid(winid) then
    return nil
  end
  return winid
end

local function set_winopt(winid, name, value)
  vim.api.nvim_set_option_value(name, value, { win = winid, scope = 'local' })
end

local function calc_float_config(size)
  size = size or { width_percent = 70, height_percent = 80 }
  local columns = vim.o.columns
  local lines = vim.o.lines

  local width = math.max(20, math.floor(columns * size.width_percent / 100))
  local height = math.max(5, math.floor((lines - vim.o.cmdheight) * size.height_percent / 100))
  local row = math.max(0, math.floor((lines - height) / 2) - 1)
  local col = math.max(0, math.floor((columns - width) / 2))

  return {
    relative = 'editor',
    style = 'minimal',
    border = 'single',
    zindex = 100,
    width = width,
    height = height,
    row = row,
    col = col,
    focusable = false,
    noautocmd = true,
  }
end

local function setup_close_autocmds(winid, on_close)
  safe_del_autocmd(M.current_popup_autocmd)
  M.current_popup_autocmd = nil
  if not on_close then
    M.current_popup_autocmd = vim.api.nvim_create_autocmd({ 'InsertEnter', 'BufLeave' }, {
      buffer = 0,
      once = true,
      callback = function()
        M.close_current_popup()
      end,
    })
  end

  safe_del_autocmd(M.current_popup_winclosed_autocmd)
  M.current_popup_winclosed_autocmd = vim.api.nvim_create_autocmd('WinClosed', {
    pattern = tostring(winid),
    once = true,
    callback = function()
      reset_popup_state()
      M.current_popup_winclosed_autocmd = nil
      if on_close then on_close() end
    end,
  })
end

local function ensure_preview_window(bufnr, on_close, size)
  local winid = get_popup_winid()
  if winid ~= nil then
    return winid
  end

  winid = vim.api.nvim_open_win(bufnr, false, calc_float_config(size))
  M.current_popup = { winid = winid }
  setup_close_autocmds(winid, on_close)
  if on_close then
    local parent = vim.api.nvim_get_current_win()
    local function close()
      M.close_current_popup()
      on_close()
      if vim.api.nvim_win_is_valid(parent) then
        vim.api.nvim_set_current_win(parent)
      end
    end
    for _, key in ipairs(preview_close_keys) do
      vim.keymap.set('n', key, close, { buffer = bufnr, nowait = true, silent = true })
    end
    M.current_popup.keymap_buf = bufnr
  end
  return winid
end

local _preview_buf = nil

local function get_or_create_preview_buf()
  if _preview_buf and vim.api.nvim_buf_is_valid(_preview_buf) then
    return _preview_buf
  end
  _preview_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[_preview_buf].buftype = 'nofile'
  vim.bo[_preview_buf].bufhidden = 'hide'
  vim.bo[_preview_buf].swapfile = false
  return _preview_buf
end

local function is_binary_file(file_path)
  local fd = vim.uv.fs_open(file_path, 'r', 438)
  if not fd then return false end
  local data = vim.uv.fs_read(fd, 512, 0)
  vim.uv.fs_close(fd)
  if not data then return false end
  return data:find('\0') ~= nil
end

-- Whether snacks.image recognizes this path as a renderable image format.
local function image_supported(file_path)
  local ok, supported = pcall(function()
    return Snacks and Snacks.image and Snacks.image.supports_file(file_path)
  end)
  return ok and supported == true
end

-- Drop any leftover snacks.image placement/extmarks on the reused preview buffer.
local function clear_image(bufnr)
  pcall(function()
    local placement = Snacks.image.placement
    placement.clean(bufnr)
    vim.api.nvim_buf_clear_namespace(bufnr, placement.ns, 0, -1)
  end)
end

function M.close_current_popup()
  local winid = get_popup_winid()

  safe_del_autocmd(M.current_popup_autocmd)
  M.current_popup_autocmd = nil
  safe_del_autocmd(M.current_popup_winclosed_autocmd)
  M.current_popup_winclosed_autocmd = nil

  reset_popup_state()

  if _preview_buf and vim.api.nvim_buf_is_valid(_preview_buf) then
    clear_image(_preview_buf)
  end

  if winid ~= nil then
    pcall(vim.api.nvim_win_close, winid, true)
  end
end

-- A caller with an on_close callback manages the popup lifetime itself.
function M.preview(file_path, on_close, size, neighbors)
  local bufnr = get_or_create_preview_buf()
  local winid = ensure_preview_window(bufnr, on_close, size)

  if not vim.api.nvim_win_is_valid(winid) then
    M.close_current_popup()
    winid = ensure_preview_window(bufnr, on_close, size)
  end

  if vim.api.nvim_win_get_buf(winid) ~= bufnr then
    vim.api.nvim_win_set_buf(winid, bufnr)
  end

  clear_image(bufnr)
  local popup = M.current_popup
  local native_image = image_preview.supports(file_path)
  if not popup.images and (native_image or (neighbors and #neighbors > 0)) then
    popup.images = image_preview.new(winid, bufnr)
  end
  if not native_image and popup.images then popup.images.update(nil, neighbors) end
  if native_image or image_supported(file_path) then
    vim.bo[bufnr].modifiable = true
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, {})
    vim.bo[bufnr].modifiable = false
    vim.bo[bufnr].filetype = native_image and '' or 'image'

    if vim.api.nvim_win_is_valid(winid) then
      set_winopt(winid, 'number', false)
      set_winopt(winid, 'relativenumber', false)
      set_winopt(winid, 'signcolumn', 'no')
      set_winopt(winid, 'foldcolumn', '0')
      set_winopt(winid, 'cursorline', false)
      set_winopt(winid, 'wrap', false)
      set_winopt(winid, 'winhighlight', 'Normal:Normal,FloatBorder:Fg')
      pcall(vim.api.nvim_win_set_cursor, winid, { 1, 0 })
    end

    if native_image then
      popup.images.update(file_path, neighbors)
    else
      pcall(function()
        Snacks.image.buf.attach(bufnr, { src = file_path })
      end)
    end

    return M.current_popup
  end

  vim.bo[bufnr].modifiable = true
  local binary = is_binary_file(file_path)
  if binary then
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { '', '  [Binary file]' })
    vim.bo[bufnr].filetype = ''
  else
    local lines = vim.fn.readfile(file_path, 'b')
    -- Binary-mode readfile keeps an empty final item when the file ends in LF.
    for i = 1, #lines - 1 do
      lines[i] = lines[i]:gsub('\r$', '')
    end
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
    local ft = vim.filetype.match({ filename = file_path }) or ''
    vim.bo[bufnr].filetype = ft
    if ft ~= '' then
      pcall(vim.treesitter.start, bufnr, ft)
    end
  end
  vim.bo[bufnr].modifiable = false

  if vim.api.nvim_win_is_valid(winid) then
    set_winopt(winid, 'number', not binary)
    set_winopt(winid, 'relativenumber', false)
    set_winopt(winid, 'signcolumn', 'no')
    set_winopt(winid, 'foldcolumn', '0')
    set_winopt(winid, 'cursorline', false)
    set_winopt(winid, 'wrap', false)
    set_winopt(winid, 'winhighlight', 'Normal:Normal,FloatBorder:Fg')
    pcall(vim.api.nvim_win_set_cursor, winid, { 1, 0 })
  end

  return M.current_popup
end

function M.get_preview_buf()
  return _preview_buf
end

return M
