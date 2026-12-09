local root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2))))
vim.opt.runtimepath:prepend(root)
vim.g.loaded_python3_provider = 0

local loader = require('lu5je0.ext.loader')
local ext_load = loader.ext_load
loader.ext_load = function(opts)
  if opts.name == 'paste-image' then
    ext_load(opts)
  end
end
require('lu5je0.ext-config')
loader.ext_load = ext_load

local clipboard = require('lu5je0.ext.paste-image.clipboard')
local complete
clipboard.read = function(done)
  complete = done
end

local folder = vim.fn.tempname() .. ' (文档)'
vim.api.nvim_buf_set_name(0, vim.fs.joinpath(folder, '笔记.md'))
vim.bo.filetype = 'markdown'
vim.api.nvim_set_current_line('你好')

assert(not package.loaded['lu5je0.ext.paste-image'])
vim.cmd.PastifyAfter()
assert(package.loaded['lu5je0.ext.paste-image'])
complete('x', 'text/plain')
assert(vim.api.nvim_get_current_line() == '你x好')

vim.api.nvim_win_set_cursor(0, { 1, 0 })
vim.cmd.Pastify()
complete('first\r\nsecond', 'text/plain')
assert(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), { 'first', 'second你x好' }))

local png = vim.base64.decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9ZrFoAAAAASUVORK5CYII=')
local second = vim.api.nvim_create_buf(true, false)
local buf = vim.api.nvim_get_current_buf()
local timestamp = os.date
os.date = function()
  return '_2026-12-09_00-00-00'
end
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vim.cmd.Pastify()
vim.api.nvim_set_current_buf(second)
complete(png, 'image/png')
assert(vim.api.nvim_get_current_buf() == second)
assert(vim.api.nvim_get_current_line() == '')
vim.api.nvim_set_current_buf(buf)

local lines = vim.api.nvim_buf_get_lines(buf, 0, 1, false)
assert(lines[1]:match('^!%[%]%(/'))
assert(lines[1]:find('%20%28', 1, true))
local first = vim.fs.joinpath(folder, 'assets/images/笔记_2026-12-09_00-00-00.png')
assert(vim.fn.readblob(first) == png)
vim.cmd.Pastify()
complete(png, 'image/png')
local next_path = first:gsub('%.png$', '_2.png')
assert(vim.fn.readblob(next_path) == png)
os.date = timestamp

local messages = {}
vim.notify = function(message)
  messages[#messages + 1] = message
end
local before = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
vim.cmd.Pastify()
complete('invalid png', 'image/png')
assert(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), before))
assert(messages[#messages]:find('PNG', 1, true))

vim.fn.delete(folder, 'rf')
