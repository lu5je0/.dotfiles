-- Neovim 0.13 的 LSP 通过 vim.uri.from_buf 生成文档 URI，未命名 buffer 默认共用 file://。
-- 用实际 buffer 编号构造独立 URI，再由 bufadd/bufexists 将诊断映射回原 buffer。

if vim.g._fix_untitled_file_diagnostic_applied then
  return
end

local untitled_prefix = '/tmp/nvim-untitled-buffer/untitled-'

local function normalize_bufnr(bufnr)
  if bufnr == 0 then
    return vim.api.nvim_get_current_buf()
  end
  return bufnr
end

local function is_untitled_buf(bufnr)
  return vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_get_name(bufnr) == ''
end

local function untitled_uri(bufnr)
  return vim.uri.from_fname(untitled_prefix .. bufnr)
end

local function parse_untitled_bufnr(fname)
  if type(fname) ~= 'string' or not vim.startswith(fname, untitled_prefix) then
    return nil
  end
  local bufnr = tonumber(fname:match('untitled%-(%d+)$'))
  if bufnr and is_untitled_buf(bufnr) then
    return bufnr
  end
  return nil
end

local old_from_buf = vim.uri.from_buf
vim.uri.from_buf = function(bufnr)
  bufnr = normalize_bufnr(bufnr)
  if is_untitled_buf(bufnr) then
    return untitled_uri(bufnr)
  end
  return old_from_buf(bufnr)
end
-- 旧接口可能在补丁加载前已缓存原函数。
vim.uri_from_bufnr = vim.uri.from_buf

local old_bufadd = vim.fn.bufadd
vim.fn.bufadd = function(fname)
  local bufnr = parse_untitled_bufnr(fname)
  if bufnr then
    return bufnr
  end
  return old_bufadd(fname)
end

local old_bufexists = vim.fn.bufexists
vim.fn.bufexists = function(fname)
  local bufnr = parse_untitled_bufnr(fname)
  if bufnr then
    return 1
  end
  return old_bufexists(fname)
end

vim.g._fix_untitled_file_diagnostic_applied = true
