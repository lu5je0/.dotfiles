local api = vim.api
local M = {}

local session = require('lu5je0.ext.terminal.session')
local winbar = require('lu5je0.ext.terminal.winbar')

local env = require('lu5je0.misc.env-keeper').keeper { terminal_direction = 'float' }
local shell = { tabs = {} }
local lazygit = { tabs = {}, cmd = { 'lazygit' } }
local sizes = {}
M.directions = { float = true, horizontal = true, vertical = true }

local function is_open(panel)
  return panel.win and api.nvim_win_is_valid(panel.win)
end

local function current_direction()
  if shell.direction then
    return shell.direction
  end
  local direction = env.terminal_direction
  return M.directions[direction] and direction or 'float'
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
  local tab = session.get(api.nvim_win_get_buf(panel.win))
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
    winbar.update(shell)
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
  if not session.unregister(tab) then
    return
  end
  local panel = tab.panel
  local index = tab_index(panel, tab)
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
  session.destroy(tab, exited)
  if panel == shell then
    winbar.update(shell)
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
  local tab = session.start(panel, id, opts, remove_tab)
  if tab then
    panel.tabs[#panel.tabs + 1] = tab
  end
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

function M.change_direction(direction)
  env.terminal_direction = direction
  local tab = tab_for(shell, {})
  if tab then
    show(shell, tab, direction, {})
  end
end

function M.send(cmd, opts)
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
  session.send(tab, cmd)
end

function M.add_tab()
  if not is_open(shell) then
    return
  end
  local tab = new_tab(shell, {})
  if tab then
    show(shell, tab, shell.direction, {})
  end
end

function M.cycle_tab(step)
  local index = tab_index(shell, shell.active)
  if index and #shell.tabs > 1 then
    show(shell, shell.tabs[(index - 1 + step) % #shell.tabs + 1], shell.direction, {})
  elseif shell.active and is_open(shell) then
    focus_panel(shell, shell.active)
  end
end

function M.select_tab(id)
  local tab = find_tab(shell, id)
  if tab and tab ~= shell.active and is_open(shell) then
    vim.cmd.stopinsert()
    show(shell, tab, shell.direction, {})
  end
end

function M.click(win, id, close)
  if not is_open(shell) or win ~= shell.win then
    return
  end
  local tab = session.get(id)
  vim.schedule(function()
    if not is_open(shell) or shell.win ~= win then
      return
    end
    if id == 0 then
      M.add_tab()
    elseif tab and session.get(tab.buf) == tab then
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

function M.toggle_lazygit()
  if is_open(lazygit) then
    hide(lazygit)
  else
    local tab = tab_for(lazygit, {})
    if tab then
      show(lazygit, tab, 'float', {})
    end
  end
end

function M.is_shell_tab(tab)
  return tab and tab.panel == shell
end

function M.resume_input(buf)
  local tab = session.get(buf)
  local win = api.nvim_get_current_win()
  if not tab or tab.normal or tab.panel.win ~= win then
    return
  end
  vim.schedule(function()
    if tab.panel.win == win and api.nvim_get_current_win() == win and api.nvim_get_current_buf() == tab.buf and not tab.normal then
      vim.cmd.startinsert()
    end
  end)
end

function M.refresh_winbar()
  winbar.update(shell)
end

function M.resize_floats()
  for _, panel in ipairs { shell, lazygit } do
    if is_open(panel) and panel.direction == 'float' then
      api.nvim_win_set_config(panel.win, float_config())
    end
  end
  M.refresh_winbar()
end

return M
