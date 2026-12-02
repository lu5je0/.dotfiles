local api = vim.api
local M = {}

local env = require('lu5je0.misc.env-keeper').keeper { terminal_direction = 'float' }
local shell = { tabs = {} }
local lazygit = { tabs = {}, cmd = { 'lazygit' } }
local sessions = {}
local sizes = {}
local directions = { float = true, horizontal = true, vertical = true }

local function is_open(panel)
  return panel.win and api.nvim_win_is_valid(panel.win)
end

local function current_direction()
  if shell.direction then
    return shell.direction
  end
  local direction = env.terminal_direction
  return directions[direction] and direction or 'float'
end

local function float_config()
  local columns, lines = vim.o.columns, vim.o.lines - vim.o.cmdheight
  local width = math.max(1, math.min(columns - 2, math.max(80, columns - 20)))
  local height = math.max(1, math.min(lines - 2, math.max(20, lines - 10)))
  return {
    relative = 'editor',
    row = math.max(0, math.floor((lines - height - 2) / 2)),
    col = math.max(0, math.floor((columns - width - 2) / 2)),
    width = width,
    height = height,
    border = 'single',
    style = 'minimal',
    zindex = 55,
  }
end

local function save_view(panel)
  local tab = sessions[api.nvim_win_get_buf(panel.win)]
  if tab then
    tab.view = api.nvim_win_call(panel.win, vim.fn.winsaveview)
  end
end

local function restore_view(win, tab)
  if tab.view then
    api.nvim_win_call(win, function()
      vim.fn.winrestview(tab.view)
    end)
  end
end

local function tab_index(panel, target)
  for index, tab in ipairs(panel.tabs) do
    if tab == target then
      return index
    end
  end
end

local function hide(panel)
  if not is_open(panel) then
    return
  end
  local win = panel.win
  local focused = win == api.nvim_get_current_win()
  if focused then
    vim.cmd.stopinsert()
  end
  save_view(panel)
  if panel.direction == 'horizontal' then
    sizes.horizontal = api.nvim_win_get_height(win)
  elseif panel.direction == 'vertical' then
    sizes.vertical = api.nvim_win_get_width(win)
  end
  local ok, err = pcall(api.nvim_win_hide, win)
  if not ok then
    -- A split can become the last window after its editing window is closed.
    if not tostring(err):find('E444', 1, true) then
      error(err)
    end
    vim.w[win].terminal_winbar = nil
    vim.wo[win].winbar = ''
    vim.wo[win].winfixheight = false
    vim.wo[win].winfixwidth = false
    local buf = vim.fn.bufnr('#')
    if buf < 0 or not vim.bo[buf].buflisted then
      buf = api.nvim_create_buf(true, false)
    end
    api.nvim_win_set_buf(win, buf)
  end
  panel.win = nil
  if focused and panel.origin and api.nvim_win_is_valid(panel.origin) then
    api.nvim_set_current_win(panel.origin)
  end
end

local function clip(text, width)
  if width < 1 then
    return ''
  end
  if vim.fn.strdisplaywidth(text) <= width then
    return text
  end
  local chars = math.min(vim.fn.strchars(text), width - 1)
  local prefix = vim.fn.strcharpart(text, 0, chars)
  while vim.fn.strdisplaywidth(prefix) >= width do
    chars = chars - 1
    prefix = vim.fn.strcharpart(text, 0, chars)
  end
  return prefix .. '…'
end

local function render_bar()
  if not is_open(shell) or vim.w[shell.win].terminal_winbar ~= api.nvim_win_get_buf(shell.win) then
    return
  end
  if #shell.tabs < 2 then
    vim.wo[shell.win].winbar = ''
    return
  end
  local width = api.nvim_win_get_width(shell.win)
  local labels, widths, first, last = {}, {}, 1, 1
  local total = 3
  local max_label = math.min(18, math.max(1, math.floor((width - 7) / 2) - 5))
  for i, tab in ipairs(shell.tabs) do
    labels[i] = clip(tab.id .. ' ' .. tab.name, math.min(max_label, width - 8))
    widths[i] = vim.fn.strdisplaywidth(labels[i]) + 5
    total = total + widths[i]
    if tab == shell.active then
      first, last = i, i
    end
  end
  local remaining = width - 3 - (total > width and 4 or 0) - (widths[first] or 0)
  while labels[first - 1] or labels[last + 1] do
    local left = widths[first - 1] or math.huge
    local right = widths[last + 1] or math.huge
    if right <= remaining then
      last, remaining = last + 1, remaining - right
    elseif left <= remaining then
      first, remaining = first - 1, remaining - left
    else
      break
    end
  end

  local bar = {}
  local click = "%%%d@v:lua.require'lu5je0.ext.terminal'._click%s@"
  local function overflow(index, arrow)
    local tab = shell.tabs[index]
    if tab and width >= 12 then
      bar[#bar + 1] = '%#BufferLineFill#' .. click:format(tab.buf, '') .. arrow .. '%T'
    end
  end
  overflow(first - 1, '‹ ')
  for i = first, last do
    local tab = shell.tabs[i]
    if not tab or width < 8 then
      break
    end
    local selected = tab == shell.active and 'Selected' or ''
    bar[#bar + 1] = ('%%#BufferLineBuffer%s#' .. click .. ' %s %%T'):format(selected, tab.buf, '', labels[i]:gsub('%%', '%%%%'))
    bar[#bar + 1] = ('%%#BufferLineClose%s#' .. click .. ' × %%T'):format(selected, tab.buf, '_close')
  end
  overflow(last + 1, ' ›')
  bar[#bar + 1] = '%#BufferLineFill#%=' .. click:format(0, '') .. (width >= 3 and ' + ' or '+') .. '%T'
  vim.wo[shell.win].winbar = table.concat(bar)
end

local function focus_panel(panel, tab)
  local prev = api.nvim_get_current_win()
  if prev ~= panel.win then
    panel.origin = prev
    api.nvim_set_current_win(panel.win)
  end
  if api.nvim_get_current_win() == panel.win and api.nvim_get_current_buf() == tab.buf then
    if not tab.normal then
      vim.cmd.startinsert()
    end
  end
end

local function set_buffer(panel, tab, opening)
  local win = panel.win
  local switching = api.nvim_win_get_buf(win) ~= tab.buf
  if switching then
    save_view(panel)
    api.nvim_win_set_buf(win, tab.buf)
  end
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = 'no'
  vim.wo[win].foldcolumn = '0'
  vim.wo[win].statuscolumn = ''
  vim.wo[win].foldenable = false
  vim.wo[win].spell = false
  if panel == shell then
    vim.w[win].terminal_winbar = tab.buf
    render_bar()
  end
  if opening or switching then
    restore_view(win, tab)
  end
end

local function show(panel, tab, direction, opts)
  if is_open(panel) and (panel.direction ~= direction or api.nvim_win_get_tabpage(panel.win) ~= api.nvim_get_current_tabpage()) then
    hide(panel)
  end

  panel.active = tab
  local opening = not is_open(panel)
  if opening then
    local config = direction == 'float' and float_config() or {
      win = -1,
      split = direction == 'horizontal' and 'below' or 'right',
    }
    panel.origin = api.nvim_get_current_win()
    panel.win = api.nvim_open_win(tab.buf, false, config)
    panel.direction = direction
    if direction == 'float' then
      vim.wo[panel.win].winhighlight = 'NormalFloat:Normal,FloatBorder:Normal'
      vim.wo[panel.win].winblend = 0
    end
  end
  if direction == 'horizontal' then
    if opts.size or not vim.wo[panel.win].winfixheight then
      api.nvim_win_set_height(panel.win, opts.size or sizes.horizontal or 18)
    end
    vim.wo[panel.win].winfixheight = true
  elseif direction == 'vertical' then
    if opts.size or not vim.wo[panel.win].winfixwidth then
      api.nvim_win_set_width(panel.win, opts.size or sizes.vertical or math.max(1, math.floor(vim.o.columns * 0.4)))
    end
    vim.wo[panel.win].winfixwidth = true
  end
  set_buffer(panel, tab, opening)
  if direction == 'float' or opts.go_back ~= true then
    focus_panel(panel, tab)
  elseif api.nvim_get_current_win() == panel.win and panel.origin and api.nvim_win_is_valid(panel.origin) then
    vim.cmd.stopinsert()
    api.nvim_set_current_win(panel.origin)
  end
end

local function remove_tab(tab, exited)
  if sessions[tab.buf] ~= tab then
    return
  end
  local panel = tab.panel
  local index = tab_index(panel, tab)
  sessions[tab.buf] = nil
  table.remove(panel.tabs, index)
  if tab == panel.active then
    panel.active = panel.tabs[index] or panel.tabs[index - 1]
    if is_open(panel) and api.nvim_win_get_buf(panel.win) == tab.buf then
      if panel.active then
        local focused = api.nvim_get_current_win() == panel.win
        if focused then
          vim.cmd.stopinsert()
        end
        set_buffer(panel, panel.active)
        if focused then
          focus_panel(panel, panel.active)
        end
      else
        hide(panel)
      end
    end
  end
  if api.nvim_buf_is_valid(tab.buf) then
    if not exited then
      pcall(vim.fn.jobstop, tab.job)
    end
    api.nvim_buf_delete(tab.buf, { force = true })
  end
  if panel == shell then
    render_bar()
  end
end

local function find_tab(panel, id)
  for _, tab in ipairs(panel.tabs) do
    if tab.id == id then
      return tab
    end
  end
end

local function new_tab(panel, opts)
  local id = opts.id or 1
  while find_tab(panel, id) do
    id = id + 1
  end
  local buf = api.nvim_create_buf(false, false)
  local tab = {
    buf = buf,
    id = id,
    name = vim.fn.strtrans(opts.name or vim.fs.basename(vim.o.shell)),
    panel = panel,
  }
  vim.bo[buf].bufhidden = 'hide'
  vim.bo[buf].swapfile = false
  sessions[buf] = tab

  local cwd = vim.fn.getcwd()
  local dir = opts.dir == 'git_dir' and (vim.fs.root(cwd, '.git') or cwd) or (opts.dir and vim.fn.expand(opts.dir) or cwd)
  local ok, job = pcall(api.nvim_buf_call, buf, function()
    return vim.fn.jobstart(panel.cmd or vim.o.shell, {
      term = true,
      cwd = dir,
      on_exit = function()
        vim.schedule(function()
          remove_tab(tab, true)
        end)
      end,
    })
  end)
  if not ok or job <= 0 then
    sessions[buf] = nil
    api.nvim_buf_delete(buf, { force = true })
    vim.notify('启动终端失败：' .. tostring(job), vim.log.levels.ERROR)
    return
  end
  tab.job = job
  panel.tabs[#panel.tabs + 1] = tab
  api.nvim_create_autocmd('BufUnload', {
    buffer = buf,
    once = true,
    callback = function()
      vim.schedule(function()
        remove_tab(tab, true)
      end)
    end,
  })
  return tab
end

local function tab_for(panel, opts)
  local tab = opts.id and find_tab(panel, opts.id) or (not opts.id and panel.active)
  return tab or new_tab(panel, opts)
end

function M.toggle(opts)
  opts = opts or {}
  if is_open(lazygit) and api.nvim_get_current_win() == lazygit.win then
    hide(lazygit)
    return
  end
  local direction = opts.direction or current_direction()
  if is_open(shell) and api.nvim_win_get_tabpage(shell.win) == api.nvim_get_current_tabpage() and shell.direction == direction and (not opts.id or (shell.active and shell.active.id == opts.id)) then
    hide(shell)
    return
  end
  local tab = tab_for(shell, opts)
  if tab then
    show(shell, tab, direction, opts)
  end
end

function M.change_terminal_direction(direction)
  env.terminal_direction = direction
  local tab = tab_for(shell, {})
  if tab then
    show(shell, tab, direction, {})
  end
end

function M.send_to_terminal(cmd, opts)
  opts = opts or {}
  local tab = tab_for(shell, opts)
  if not tab then
    return
  end
  if opts.open ~= false then
    show(shell, tab, opts.direction or current_direction(), {
      size = opts.size,
      go_back = opts.go_back == true or opts.go_back == 1,
    })
  elseif not shell.active or shell.active == tab then
    shell.active = tab
    hide(shell)
  end
  api.nvim_chan_send(tab.job, cmd .. '\r')
end

function M.run_select_in_terminal()
  M.send_to_terminal(require('lu5je0.core.visual').get_visual_selection_as_string())
end

local function add_tab()
  if not is_open(shell) then
    return
  end
  local tab = new_tab(shell, {})
  if tab then
    show(shell, tab, shell.direction, {})
  end
end

local function cycle_tab(step)
  local index = tab_index(shell, shell.active)
  if index and #shell.tabs > 1 then
    show(shell, shell.tabs[(index - 1 + step) % #shell.tabs + 1], shell.direction, {})
  elseif shell.active and is_open(shell) then
    focus_panel(shell, shell.active)
  end
end

local function click_tab(id, button, close)
  if button ~= 'l' or not is_open(shell) or vim.fn.getmousepos().winid ~= shell.win then
    return
  end
  local win = shell.win
  local tab = sessions[id]
  vim.schedule(function()
    if not is_open(shell) or shell.win ~= win then
      return
    end
    if id == 0 then
      add_tab()
    elseif tab and sessions[tab.buf] == tab then
      if close then
        remove_tab(tab, false)
      elseif tab ~= shell.active then
        show(shell, tab, shell.direction, {})
      else
        focus_panel(shell, tab)
      end
    end
  end)
end

function M._click(id, _, button)
  click_tab(id, button, false)
end

function M._click_close(id, _, button)
  click_tab(id, button, true)
end

local function toggle_lazygit()
  if is_open(lazygit) then
    hide(lazygit)
  else
    local tab = tab_for(lazygit, {})
    if tab then
      show(lazygit, tab, 'float', {})
    end
  end
end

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
  if opts.direction and not directions[opts.direction] then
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

local function setup_commands()
  local function command_opts(args)
    local opts = parse_options(args.args)
    opts.id = args.count > 0 and args.count or nil
    return opts
  end
  api.nvim_create_user_command('ToggleTerm', function(args)
    M.toggle(command_opts(args))
  end, { nargs = '?', count = 0 })
  api.nvim_create_user_command('TermExec', function(args)
    local opts = command_opts(args)
    if not opts.cmd then
      error('TermExec 需要 cmd= 参数')
    end
    opts.go_back = opts.go_back ~= '0'
    opts.open = opts.open ~= '0'
    M.send_to_terminal(opts.cmd, opts)
  end, { nargs = '?', count = 0 })
end

local function setup_buffer(buf)
  local opts = { buffer = buf, silent = true }
  vim.keymap.set('n', '<C-a>', '<Nop>', opts)
  vim.keymap.set('n', '<C-x>', '<Nop>', opts)
  local tab = sessions[buf]
  if tab and tab.panel == shell then
    vim.keymap.set('n', '<C-w>c', add_tab, opts)
    vim.keymap.set('n', '<C-w>p', function()
      cycle_tab(-1)
    end, opts)
    vim.keymap.set('n', '<C-w>n', function()
      cycle_tab(1)
    end, opts)
    vim.keymap.set('t', '<C-w>c', [[<C-\><C-n><Cmd>lua require('lu5je0.ext.terminal')._new_tab()<CR>]], opts)
    vim.keymap.set('t', '<C-w>p', [[<C-\><C-n><Cmd>lua require('lu5je0.ext.terminal')._cycle(-1)<CR>]], opts)
    vim.keymap.set('t', '<C-w>n', [[<C-\><C-n><Cmd>lua require('lu5je0.ext.terminal')._cycle(1)<CR>]], opts)
  elseif not tab and api.nvim_get_current_buf() == buf then
    vim.cmd.startinsert()
  end
end

M._new_tab = add_tab
M._cycle = cycle_tab

function M._normal_mode()
  local tab = sessions[api.nvim_get_current_buf()]
  if tab then
    tab.normal = true
  end
end

function M.setup()
  setup_commands()
  local group = api.nvim_create_augroup('DotfilesTerminal', { clear = true })
  api.nvim_create_autocmd('TermOpen', {
    group = group,
    callback = function(ev)
      setup_buffer(ev.buf)
    end,
  })
  -- TermOpen can itself be the first lazy-load trigger.
  if vim.bo.buftype == 'terminal' then
    setup_buffer(api.nvim_get_current_buf())
  end
  api.nvim_create_autocmd('TermEnter', {
    group = group,
    callback = function(ev)
      local tab = sessions[ev.buf]
      if tab then
        tab.normal = false
      end
    end,
  })
  api.nvim_create_autocmd({ 'BufEnter', 'WinEnter' }, {
    group = group,
    callback = function(ev)
      local tab = sessions[ev.buf]
      local win = api.nvim_get_current_win()
      if not tab or tab.normal or tab.panel.win ~= win then
        return
      end
      vim.schedule(function()
        if tab.panel.win == win and api.nvim_get_current_win() == win and api.nvim_get_current_buf() == tab.buf and not tab.normal then
          vim.cmd.startinsert()
        end
      end)
    end,
  })
  api.nvim_create_autocmd('VimResized', {
    group = group,
    callback = function()
      for _, panel in ipairs { shell, lazygit } do
        if is_open(panel) and panel.direction == 'float' then
          api.nvim_win_set_config(panel.win, float_config())
        end
      end
      render_bar()
    end,
  })
  api.nvim_create_autocmd('WinResized', { group = group, callback = render_bar })

  local toggle = [[<Cmd>lua require('lu5je0.ext.terminal').toggle()<CR>]]
  for _, lhs in ipairs { '<M-i>', '<D-i>', '<C-}>' } do
    vim.keymap.set('n', lhs, lhs == '<C-}>' and [[<Cmd>lua require('lu5je0.ext.terminal')._toggle_count()<CR>]] or toggle, { silent = true })
    vim.keymap.set('i', lhs, '<Esc>' .. toggle, { silent = true })
    vim.keymap.set('t', lhs, [[<C-\><C-n>]] .. toggle, { silent = true })
  end
  for key, direction in pairs { L = 'vertical', J = 'horizontal', F = 'float' } do
    local rhs = ([[<C-\><C-n><Cmd>lua require('lu5je0.ext.terminal').change_terminal_direction('%s')<CR>]]):format(direction)
    vim.keymap.set('t', '<C-w>' .. key, rhs, { silent = true })
  end
  for _, key in ipairs { 'h', 'j', 'k', 'l' } do
    vim.keymap.set('t', '<C-' .. key .. '>', [[<C-\><C-n><C-w>]] .. key, { silent = true })
  end
  vim.keymap.set('t', '<C-q>', [[<C-\><C-n><Cmd>lua require('lu5je0.ext.terminal')._normal_mode()<CR>]], { silent = true })
  vim.keymap.set('n', '<leader>go', toggle_lazygit, { silent = true })
end

function M._toggle_count()
  M.toggle { id = vim.v.count > 0 and vim.v.count or nil }
end

return M
