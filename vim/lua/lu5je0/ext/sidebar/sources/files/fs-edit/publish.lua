-- Publish a completed entry only if its name is still free. A separate
-- lstat followed by uv.fs_rename or cp to the final name can clobber files.
local M = {}
local has_ffi, ffi = pcall(require, 'ffi')
local rename
M.EXDEV = 18

if has_ffi then
  ffi.cdef('char *strerror(int);')
  if ffi.os == 'OSX' then
    ffi.cdef('int renamex_np(const char *, const char *, unsigned int);')
    local RENAME_EXCL = 4
    rename = function(src, dst) return ffi.C.renamex_np(src, dst, RENAME_EXCL) end
  elseif ffi.os == 'Linux' then
    ffi.cdef('int renameat2(int, const char *, int, const char *, unsigned int);')
    local AT_FDCWD, RENAME_NOREPLACE = -100, 1
    rename = function(src, dst) return ffi.C.renameat2(AT_FDCWD, src, AT_FDCWD, dst, RENAME_NOREPLACE) end
  end
end

function M.exclusive(src, dst)
  if not rename then return false, 'exclusive rename unavailable' end
  local ok, result = pcall(rename, src, dst)
  if not ok then return false, result end
  if result == 0 then return true end
  local code = ffi.errno()
  return false, ffi.string(ffi.C.strerror(code)) .. ': ' .. dst, code
end

function M.copy(src, dst, inspect)
  local parent = vim.fs.dirname(dst)
  -- Keep the staging area out of the input to a recursive copy.
  if vim.startswith(dst, src .. '/') then parent = vim.fs.dirname(src) end
  local temp, err = vim.uv.fs_mkdtemp(parent .. '/.fs-edit-XXXXXX')
  if not temp then return false, err end
  local staged = temp .. '/entry'
  local ok, msg = pcall(vim.fn.system, { 'cp', '-a', src, staged })
  if ok and vim.v.shell_error == 0 then
    if inspect then ok, msg = pcall(inspect, staged) end
    if ok then ok, msg = M.exclusive(staged, dst) end
  else
    ok = false
  end
  if not ok then vim.fn.delete(staged, 'rf') end
  vim.uv.fs_rmdir(temp)
  return ok, msg
end

function M.move(src, dst)
  local ok, err, code = M.exclusive(src, dst)
  if code ~= M.EXDEV then return ok, err end
  ok, err = M.copy(src, dst)
  if not ok then return false, err end
  if vim.fn.delete(src, 'rf') ~= 0 then return false, 'could not remove source after copying: ' .. src end
  return true
end

return M
