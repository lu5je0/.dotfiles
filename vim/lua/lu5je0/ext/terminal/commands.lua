local api = vim.api
local M = {}

local panel = require('lu5je0.ext.terminal.panel')

local function parse_options(args)
  local opts = {}
  local known = { direction = true, dir = true, name = true, size = true, cmd = true, go_back = true, open = true }
  while args ~= '' do
    local key, value = args:match('^%s*([%a_]+)=(.*)$')
    if not key or not known[key] then
      error('终端参数无效：' .. args)
    end
    local quote = value:sub(1, 1)
    if quote == '"' or quote == "'" then
      local close = value:find(quote, 2, true)
      while close and not (value:sub(close + 1):match('^%s+[a-z_]+=') or vim.trim(value:sub(close + 1)) == '') do
        close = value:find(quote, close + 1, true)
      end
      if not close then
        error('终端参数缺少结束引号：' .. key)
      end
      opts[key], args = value:sub(2, close - 1), vim.trim(value:sub(close + 1))
    else
      opts[key], args = value:match('^(%S+)%s*(.*)$')
      if not args then
        error('终端参数缺少值：' .. key)
      end
    end
  end
  if opts.direction and not panel.directions[opts.direction] then
    error('终端方向无效：' .. opts.direction)
  end
  if opts.size then
    opts.size = tonumber(opts.size)
    if not opts.size or opts.size < 1 or opts.size % 1 ~= 0 then
      error('终端尺寸必须为正整数')
    end
  end
  return opts
end

function M.setup()
  local function command_opts(args)
    local opts = parse_options(args.args)
    opts.id = args.count > 0 and args.count or nil
    return opts
  end
  api.nvim_create_user_command('ToggleTerm', function(args)
    panel.toggle(command_opts(args))
  end, { nargs = '?', count = 0 })
  api.nvim_create_user_command('TermExec', function(args)
    local opts = command_opts(args)
    if not opts.cmd then
      error('TermExec 需要 cmd= 参数')
    end
    opts.go_back = opts.go_back ~= '0'
    opts.open = opts.open ~= '0'
    panel.send(opts.cmd, opts)
  end, { nargs = '?', count = 0 })
end

return M
