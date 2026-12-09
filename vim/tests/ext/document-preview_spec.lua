local root = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2))))
vim.opt.runtimepath:prepend(root)

for _, executable in ipairs { 'node', 'curl' } do
  if vim.fn.executable(executable) == 0 then
    print('SKIP document-preview: ' .. executable .. ' is missing')
    return
  end
end

local loader = require('lu5je0.ext.loader')
local ext_load = loader.ext_load
loader.ext_load = function(opts)
  if opts.name == 'document-preview' then
    ext_load(opts)
  end
end
require('lu5je0.ext-config')
loader.ext_load = ext_load

local opened
vim.ui.open = function(uri)
  opened = uri
  return {}
end

local function request(url)
  return vim.system({ 'curl', '--noproxy', '*', '-fsS', '--max-time', '2', url }, { text = true }):wait()
end

local source_dir = vim.fn.tempname() .. ' 预览 #'
vim.fn.mkdir(source_dir)
vim.fn.writefile({ '<svg xmlns="http://www.w3.org/2000/svg"></svg>' }, source_dir .. '/图 片.svg')
local file = source_dir .. '/示例.md'
vim.api.nvim_buf_set_name(0, file)
vim.bo.filetype = 'markdown'
local lines = {
  '# 未保存',
  '',
  '| A | B |',
  '| - | - |',
  '| 1 | 2 |',
  '',
  '- [x] checked',
  '',
  '![图](./图%20片.svg)',
  '',
  '<script>alert(1)</script>',
}
vim.list_extend(lines, vim.split(('\n段落\n'):rep(80), '\n'))
vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
assert(not package.loaded['lu5je0.ext.document-preview'])
require('lu5je0.ext.code-runner').run_file()
assert(
  vim.wait(3000, function()
    return opened ~= nil
  end),
  'DocumentPreview did not open a page on first use'
)
assert(opened:match('^http://127%.0%.0%.1:%d+/%x+/$'))
assert(request(opened).stdout:find('./preview.js', 1, true))
assert(request(opened .. 'preview.js').stdout:find('new EventSource', 1, true))
assert(request(opened .. 'markdown-it.js').code == 0)
assert(vim.fn.filereadable(file) == 0 and vim.bo.modified, 'preview must read the unsaved buffer')

local stream = ''
local events_job = vim.system({ 'curl', '--noproxy', '*', '-fsSN', '--max-time', '10', opened .. 'events' }, {
  stdout = function(_, data)
    stream = stream .. (data or '')
  end,
})
local function wait_for(message, predicate)
  assert(vim.wait(3000, predicate), message)
end
wait_for('HTTP stream did not send initial content', function()
  return stream:find('\n\n', 1, true) ~= nil
end)

local initial = vim.json.decode(assert(stream:match('^data: (.-)\n\n')))
assert(initial.title == '示例.md')
assert(initial.source == table.concat(lines, '\n'))
assert(initial.filetype == 'markdown')
assert(initial.topline == 1)
assert(initial.bottom == false)
local asset = request(opened .. 'asset?path=' .. vim.uri_encode('./图%20片.svg'))
assert(asset.code == 0 and asset.stdout:find('<svg', 1, true))
local outside = vim.fn.tempname()
vim.fn.writefile({ 'outside' }, outside)
assert(request(opened .. 'asset?path=' .. vim.uri_encode(outside)).code == 22)

vim.api.nvim_buf_set_lines(0, 0, 1, false, { '# 已更新' })
vim.api.nvim_exec_autocmds('TextChangedI', { buffer = 0 })
wait_for('HTTP stream did not update after editing', function()
  return stream:find('# 已更新', 1, true) ~= nil
end)

local function sent_view(line, center, bottom)
  for payload in stream:gmatch('event: scroll\ndata: (.-)\n\n') do
    local view = vim.json.decode(payload)
    if view.topline == line and view.center == center and view.bottom == bottom then
      return true
    end
  end
end

local win = vim.api.nvim_get_current_win()
vim.cmd('normal! 80Gzt')
local top = vim.fn.line('w0', win)
local center = (top + vim.fn.line('w$', win)) / 2
assert(top > 1)
vim.api.nvim_exec_autocmds('WinScrolled', { pattern = tostring(win) })
wait_for('HTTP stream did not send the visible source line', function()
  return sent_view(top, center, false)
end)

vim.cmd('normal! Gzbk')
local last_page = vim.fn.line('w0', win)
local last_page_center = (last_page + vim.fn.line('w$', win)) / 2
vim.cmd('normal! j')
assert(vim.fn.line('.') == vim.fn.line('$') and vim.fn.line('w0', win) == last_page)
vim.api.nvim_exec_autocmds('CursorMoved', { buffer = 0 })
wait_for('moving the cursor to EOF without scrolling did not send the bottom state', function()
  return sent_view(last_page, last_page_center, true)
end)

vim.cmd.DocumentPreviewStop()
assert(events_job:wait(3000).code == 0 and stream:find('event: stop', 1, true))
wait_for('DocumentPreviewStop did not close the HTTP listener', function()
  return request(opened).code == 7
end)

opened = nil
vim.cmd.DocumentPreviewToggle()
wait_for('toggle did not reopen the preview', function()
  return opened ~= nil
end)
assert(request(opened).code == 0)
vim.cmd('bwipeout!')
wait_for('deleting the buffer did not close the HTTP listener', function()
  return request(opened).code == 7
end)

require('lu5je0.filetype')
opened = nil
local uml_file = source_dir .. '/Diagram.puml'
vim.api.nvim_buf_set_name(0, uml_file)
vim.bo.filetype = assert(vim.filetype.match { filename = uml_file })
assert(vim.bo.filetype == 'plantuml')
vim.api.nvim_buf_set_lines(0, 0, -1, false, { '@startuml', 'Alice -> Bob', '@enduml' })
require('lu5je0.ext.code-runner').run_file()
wait_for('PlantUML standalone preview did not open', function()
  return opened ~= nil
end)
assert(vim.fn.filereadable(uml_file) == 0)
vim.cmd.DocumentPreviewStop()

local terminal_args
local terminal_code = 0
local executable = vim.fn.executable
vim.fn.executable = function(name)
  return name == 'terminal-browser' and 1 or executable(name)
end
local system = vim.system
vim.system = function(args, opts, callback)
  if args[1] == 'terminal-browser' then
    terminal_args = args
    callback { code = terminal_code }
    return
  end
  return system(args, opts, callback)
end
vim.bo.filetype = 'markdown'
vim.api.nvim_buf_set_lines(0, 0, -1, false, { '# Terminal' })
vim.cmd('DocumentPreview terminal')
wait_for('terminal split was not requested', function()
  return terminal_args ~= nil
end)
assert(request(terminal_args[3]).code == 0)
assert(vim.deep_equal(terminal_args, { 'terminal-browser', 'open', terminal_args[3], '--split', 'right' }))
vim.cmd.DocumentPreviewStop()
wait_for('terminal preview did not close the HTTP listener', function()
  return request(terminal_args[3]).code == 7
end)

opened, terminal_args, terminal_code = nil, nil, 1
vim.env.SSH_CONNECTION = nil
local has = vim.fn.has
vim.fn.has = function(feature)
  return feature == 'ttyout' and 1 or has(feature)
end
local split = require('lu5je0.ext.document-preview.split')
split.browser = function()
  return 'chromium'
end
local split_attempted
split.open = function(_, _, _, on_close)
  split_attempted = true
  vim.schedule(function()
    on_close('图片分屏失败')
  end)
  return { close = function() end, refresh = function() end }
end
vim.cmd.DocumentPreview()
wait_for('auto did not fall back from split and terminal-browser to the system browser', function()
  return opened ~= nil
end)
assert(split_attempted and terminal_args[3] == opened)
vim.cmd.DocumentPreviewStop()

local escape
vim.api.nvim_ui_send = function(data)
  escape = data
end
local tmux = vim.env.TMUX
vim.env.TMUX = '/tmp/mdpreview-tmux'
local url = 'http://127.0.0.1:43210/123abc/'
require('lu5je0.ext.document-preview.kitty').open(url, { 'user@target', '22', 'user@jump:2222' }, 'terminal', true)
vim.env.TMUX = tmux
local inner = assert(escape:match('^\27Ptmux;(.*)\27\\$')):gsub('\27\27', '\27')
local launch = vim.json.decode(assert(inner:match('^\27P@kitty%-cmd(.*)\27\\$')))
assert(launch.cmd == 'launch' and launch.payload.location == 'vsplit' and launch.payload.keep_focus)
assert(vim.deep_equal(vim.list_slice(launch.payload.args, 5), { url, 'user@target', '22', 'user@jump:2222', 'terminal', 'yes' }))
