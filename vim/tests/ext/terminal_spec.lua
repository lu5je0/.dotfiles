local runtime = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h')
local state = vim.fn.tempname()
vim.fn.mkdir(state .. '/nvim', 'p')
vim.fn.writefile({ '#!/bin/sh', 'echo "lazygit session"', 'exec sh' }, state .. '/lazygit')
vim.uv.fs_chmod(state .. '/lazygit', 448)

local function with_editor(test)
  local child = vim.fn.jobstart({
    vim.v.progpath,
    '--embed',
    '-u',
    'NONE',
    '-i',
    'NONE',
    '-n',
    '--cmd',
    'set runtimepath^=' .. vim.fn.fnameescape(runtime),
    '--cmd',
    'set mouse=a shell=sh cmdheight=2',
  }, {
    rpc = true,
    env = {
      XDG_STATE_HOME = state,
      XDG_CONFIG_HOME = state,
      NVIM_LOG_FILE = state .. '/nvim.log',
      PATH = state .. ':' .. vim.env.PATH,
    },
  })
  assert(child > 0)
  local function rpc(method, ...)
    return vim.rpcrequest(child, method, ...)
  end
  local function eval(code, ...)
    return rpc('nvim_exec_lua', code, { ... })
  end
  local function wait_for(code, ...)
    local args = { ... }
    if not vim.wait(2000, function()
      return eval(code, unpack(args)) == true
    end, 20) then
      error(code .. '\n' .. eval("return vim.api.nvim_exec2('messages', { output = true }).output"))
    end
  end
  local function click(win, part, offset)
    local pos = eval(
      [[
      local win, label, offset = ...
      vim.cmd.redraw()
      local pos = vim.api.nvim_win_get_position(win)
      local row = pos[1] + 1 + (vim.api.nvim_win_get_config(win).relative ~= '' and 1 or 0)
      local cells = {}
      for col = 1, vim.o.columns do cells[col] = vim.fn.screenstring(row, col) end
      local line = table.concat(cells)
      local start = assert(line:find(label, 1, true), vim.inspect({ row, line, label }))
      return { row - 1, vim.fn.strdisplaywidth(line:sub(1, start - 1)) + offset }
    ]],
      win,
      part,
      offset or 0
    )
    rpc('nvim_input_mouse', 'left', 'press', '', 0, pos[1], pos[2])
    rpc('nvim_input_mouse', 'left', 'release', '', 0, pos[1], pos[2])
  end
  local ok, err = xpcall(function()
    rpc('nvim_ui_attach', 100, 40, {})
    eval([[
      package.loaded['lu5je0.ext.statusline'] = { setup = function() end }
      package.loaded['lu5je0.misc.ime'] = { setup = function() end }
      require('lu5je0.keymaps')
      require('lu5je0.ext-config')
      _G.origin = vim.api.nvim_get_current_win()
    ]])
    test(eval, wait_for, click, function(keys)
      rpc('nvim_input', keys)
    end)
    assert(eval('return vim.v.errmsg') == '', eval('return vim.v.errmsg'))
  end, debug.traceback)
  pcall(vim.fn.jobstop, child)
  if not ok then
    error(err, 0)
  end
end

local terminal_mode = "return vim.api.nvim_get_mode().mode == 't'"
local editor_mode = "return vim.api.nvim_get_current_win() == origin and vim.api.nvim_get_mode().mode == 'n'"
local current_buf = 'return vim.api.nvim_get_current_buf()'
local current_win = 'return vim.api.nvim_get_current_win()'
local in_buf = 'return vim.api.nvim_get_current_buf() == ...'
local has_output = [[
  local buf, expected = ...
  return vim.tbl_contains(vim.api.nvim_buf_get_lines(buf, 0, -1, false), expected)
]]

with_editor(function(eval, wait_for, click, press)
  assert(eval("return package.loaded['lu5je0.ext.terminal'] == nil"))
  press('<D-i>')
  wait_for(terminal_mode)
  local win, first = eval(current_win), eval(current_buf)
  assert(eval("return vim.api.nvim_win_get_config(0).relative == 'editor'"))
  assert(eval("return vim.wo.winbar == ''"))
  assert(eval([[
    return vim.api.nvim_buf_call(vim.api.nvim_win_get_buf(origin), function()
      return vim.fn.maparg('<C-w>1', 'n') == '' and vim.fn.maparg('<C-w>9', 't') == ''
    end)
  ]]))

  press('<C-w>9')
  wait_for(terminal_mode)
  assert(eval(in_buf, first) and eval("return vim.wo.winbar == ''"))

  press('<C-w>c')
  wait_for('return vim.api.nvim_get_current_buf() ~= ...', first)
  local second = eval(current_buf)
  assert(eval("return vim.wo.winbar:find('1 sh', 1, true) and vim.wo.winbar:find('2 sh', 1, true) ~= nil"))
  press('echo tab-two-only<CR>')
  wait_for(has_output, second, 'tab-two-only')
  click(win, '1 sh')
  wait_for(in_buf, first)
  wait_for(terminal_mode)
  assert(eval("return vim.wo.winbar:find('BufferLineBufferSelected#%' .. ... .. '@', 1, true) ~= nil", first))
  click(win, '+')
  wait_for("return vim.wo.winbar:find('3 sh', 1, true) ~= nil")
  local third = eval(current_buf)
  press('<C-w>p')
  wait_for(in_buf, second)
  press('<C-w>p')
  wait_for(in_buf, first)
  press('<C-w>p')
  wait_for(in_buf, third)
  press('<C-w>n')
  wait_for(in_buf, first)
  press('<C-w>n')
  wait_for(in_buf, second)
  click(win, '3 sh  ×', 6)
  wait_for('return not vim.api.nvim_buf_is_valid(...)', third)

  press('<D-i>')
  wait_for(editor_mode)
  assert(eval('return vim.api.nvim_buf_is_loaded(...)', first))
  press('<D-i>')
  wait_for(in_buf, second)
  wait_for(terminal_mode)
  press('<C-w>J')
  wait_for("return vim.api.nvim_win_get_config(0).relative == '' and vim.bo.buftype == 'terminal'")
  win = eval(current_win)
  assert(eval('return vim.api.nvim_win_get_height(0) == 18'))
  eval('vim.api.nvim_win_set_height(0, 12)')
  click(win, '1 sh')
  wait_for(in_buf, first)
  wait_for(terminal_mode)
  press('<C-w>L')
  wait_for('return vim.api.nvim_win_get_width(0) == 40')
  press('<C-w>J')
  wait_for('return vim.api.nvim_win_get_height(0) == 12')
  wait_for(terminal_mode)

  press('<C-q>')
  wait_for("return vim.api.nvim_get_mode().mode == 'nt'")
  press('ggzt')
  local cursor = eval('return vim.api.nvim_win_get_cursor(0)')
  press('<C-w>2')
  wait_for(in_buf, second)
  wait_for(terminal_mode)
  press('<C-w>1')
  wait_for(in_buf, first)
  wait_for("return vim.api.nvim_get_mode().mode == 'nt'")
  assert(vim.deep_equal(eval('return vim.api.nvim_win_get_cursor(0)'), cursor))
  press('<M-i>')
  wait_for(editor_mode)
  press('<M-i>')
  wait_for(in_buf, first)
  wait_for("return vim.api.nvim_get_mode().mode == 'nt'")

  click(eval(current_win), '×')
  wait_for(in_buf, second)
  wait_for(terminal_mode)
  assert(eval('return not vim.api.nvim_buf_is_valid(...)', first))
  assert(eval("return vim.wo.winbar == ''"))
  wait_for(has_output, second, 'tab-two-only')
  press('exit<CR>')
  wait_for(editor_mode)
  wait_for('return not vim.api.nvim_buf_is_valid(...)', second)
end)

vim.fn.delete(state .. '/nvim/nvim.env.json')
with_editor(function(eval, wait_for, _, press)
  eval([=[
    vim.cmd([[TermExec cmd="printf '%s\n' 'hello world'" direction=horizontal]])
    _G.termbuf = vim.api.nvim_win_get_buf(vim.fn.win_getid(vim.fn.winnr('$')))
    assert(vim.api.nvim_get_current_win() == origin)
  ]=])
  wait_for(has_output, eval('return termbuf'), 'hello world')
  eval('vim.cmd("ToggleTerm direction=horizontal")')
  wait_for(editor_mode)

  eval([[
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "echo 'first line'", "echo 'second line'" })
  ]])
  press('ggVj<M-i>')
  wait_for(terminal_mode)
  local buf = eval(current_buf)
  wait_for(has_output, buf, 'first line')
  wait_for(has_output, buf, 'second line')
  press('<C-w>J')
  wait_for("return vim.api.nvim_win_get_config(0).relative == '' and vim.bo.buftype == 'terminal'")
  eval('vim.api.nvim_win_close(origin, true)')
  press('<D-i>')
  wait_for("return vim.bo.buftype == '' and vim.api.nvim_buf_is_loaded(...)", buf)
end)

vim.fn.delete(state .. '/nvim/nvim.env.json')
with_editor(function(eval, wait_for, _, press)
  assert(eval("return package.loaded['lu5je0.ext.terminal'] == nil"))
  eval([[vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'echo visual-first-load' })]])
  press('ggV<M-i>')
  wait_for(terminal_mode)
  wait_for(has_output, eval(current_buf), 'visual-first-load')
end)

with_editor(function(eval, wait_for, _, press)
  press('3<C-}>')
  wait_for(terminal_mode)
  local third = eval(current_buf)
  press('<C-q>')
  wait_for("return vim.api.nvim_get_mode().mode == 'nt'")
  press('<C-w>c')
  wait_for("return vim.wo.winbar:find('3 sh', 1, true) ~= nil and vim.wo.winbar:find('1 sh', 1, true) ~= nil")
  press('<C-w>3')
  wait_for(in_buf, third)
end)

with_editor(function(eval, wait_for)
  eval([[
    require('lu5je0.ext.terminal').send_to_terminal('echo direct-entry', { open = false })
    assert(vim.api.nvim_get_current_win() == origin)
    vim.cmd('ToggleTerm')
  ]])
  wait_for(terminal_mode)
  wait_for(has_output, eval(current_buf), 'direct-entry')
end)

with_editor(function(eval, wait_for, _, press)
  local script = state .. '/run.sh'
  vim.fn.writefile({ 'echo from-code-runner' }, script)
  eval(
    [[
    local script = ...
    vim.cmd('silent edit ' .. vim.fn.fnameescape(script))
    vim.bo.filetype = 'sh'
    require('lu5je0.ext.terminal').change_terminal_direction('horizontal')
    vim.cmd.ToggleTerm()
  ]],
    script
  )
  wait_for(editor_mode)
  press(',rr')
  wait_for([[
    return vim.api.nvim_get_current_win() == origin and #vim.api.nvim_tabpage_list_wins(0) == 2
  ]])
  local shell_buf = eval('return vim.api.nvim_win_get_buf(vim.fn.win_getid(vim.fn.winnr("$")))')
  wait_for(has_output, shell_buf, 'from-code-runner')
  press(',go')
  wait_for(terminal_mode)
  local git_buf = eval(current_buf)
  assert(git_buf ~= shell_buf and eval("return vim.api.nvim_win_get_config(0).relative == 'editor' and vim.wo.winbar == ''"))
  wait_for(has_output, git_buf, 'lazygit session')
  press('<D-i>')
  wait_for(editor_mode)
  press(',go')
  wait_for(in_buf, git_buf)
end)

vim.fn.delete(state, 'rf')
print('terminal: winbar mouse input, session lifecycle and compatibility commands passed')
