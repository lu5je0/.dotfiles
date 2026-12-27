local wezterm = require('wezterm');
local mux = wezterm.mux

local is_win = string.find(wezterm.target_triple, 'windows')
local is_mac = string.find(wezterm.target_triple, 'apple')
local is_linux = string.find(wezterm.target_triple, 'linux')

-- "Thin"
-- "ExtraLight"
-- "Light"
-- "DemiLight"
-- "Book"
-- "Regular"
-- "Medium"
-- "DemiBold"
-- "Bold"
-- "ExtraBold"
-- "Black"
-- "ExtraBlack".
local font = (function()
  local r = {}
  if is_win then
    r.text_font = wezterm.font_with_fallback {
      { family = "JetBrainsMonoNL Nerd Font Mono", weight = "Medium", stretch = "Normal", style = "Normal" },
    }
    r.tab_bar_font_size = 10
    r.font_size = 12
  elseif is_mac then
    r.text_font = wezterm.font_with_fallback {
      { family = "JetBrainsMonoNL Nerd Font Mono", weight = "DemiBold", stretch = "Normal", style = "Normal" },
      { family = "PingFang SC",                    weight = "Medium",   stretch = "Normal", style = "Normal" }
    }
    r.tab_bar_font_size = 12
    r.font_size = 14.5
  elseif is_linux then
    r.text_font = wezterm.font_with_fallback {
      { family = "JetBrainsMonoNL Nerd Font Mono", weight = "Medium", stretch = "Normal", style = "Normal" },
    }
    r.tab_bar_font_size = 11
    r.font_size = 12.5
  end
  return r
end)()

local config = {
  -- color_scheme = "Gruvbox Dark (Gogh)",
  -- ./wezterm.exe ls-fonts --list-system
  font = font.text_font,
  use_ime = true,
  window_frame = {
    -- The font used in the tab bar.
    -- Roboto Bold is the default; this font is bundled
    -- with wezterm.
    -- Whatever font is selected here, it will have the
    -- main font setting appended to it to pick up any
    -- fallback fonts you may have used there.
    font_size = font.tab_bar_font_size,
    -- The size of the font in the tab bar.
    -- Default to 10.0 on Windows but 12.0 on other systems
    -- The overall background color of the tab bar when
    -- the window is focused
    active_titlebar_bg = '#3C3C3C',
    -- The overall background color of the tab bar when
    -- the window is not focused
    inactive_titlebar_bg = '#3C3C3C',
  },
  window_padding = (function()
    if is_mac then
      return {
        left = "1px",
        right = "1px",
        top = "1px",
        bottom = "1px",
      }
    else
      return {
        left = 0,
        right = 0,
        top = 0,
        bottom = 0,
      }
    end
  end)(),
  max_fps = 240,
  inactive_pane_hsb = {
    saturation = 1.0,
    brightness = 1.0,
  },
  -- window_background_opacity = 0.992,
  -- text_background_opacity = 0.9,
  color_scheme = "Gruvbox Dark (Gogh)",
  colors = {
    background = "#252525",
    tab_bar = {
      active_tab = {
        bg_color = "#3C3C3C",
        fg_color = "#c0c0c0",
        intensity = "Normal",
        underline = "None",
        italic = false,
        strikethrough = false,
      },
      inactive_tab = {
        bg_color = "#3C3C3C",
        fg_color = "#808080",
      },
      new_tab = {
        bg_color = "#3C3C3C",
        fg_color = "#aaaaaa",
      },
    },
  },
  line_height = (function()
    if is_mac then
      return 0.95
    elseif is_linux then
      return 1.05
    end
    return nil
  end)(),
  font_size = font.font_size
}

local function basename(s)
  return string.gsub(s, '(.*[/\\])(.*)', '%2')
end

config.window_decorations = "INTEGRATED_BUTTONS|RESIZE"
config.integrated_title_button_color = "auto"
config.integrated_title_button_alignment = "Right"
if is_mac then
  -- tab bar在上面
  config.hide_tab_bar_if_only_one_tab = false
  config.use_fancy_tab_bar = true
  config.tab_bar_at_bottom = false
  config.integrated_title_button_style = "MacOsNative"
elseif is_win then
  config.integrated_title_button_style = "Windows"
elseif is_linux then
  config.integrated_title_button_style = "Windows"
end

config.cursor_thickness = '0.06cell'
-- config.enable_kitty_keyboard = true

config.leader = { key = "b", mods = "CTRL", timeout_milliseconds = 10000 }
config.keys = {
  { key = "o",      mods = 'LEADER',       action = wezterm.action { ActivatePaneDirection = "Prev" } },
  { key = "o",      mods = 'LEADER|CTRL',  action = wezterm.action { ActivatePaneDirection = "Prev" } },
  { key = 'c',      mods = 'LEADER',       action = wezterm.action { SpawnTab = "DefaultDomain" } },
  { key = 'l',      mods = 'LEADER',       action = wezterm.action { ActivatePaneDirection = "Right" } },
  { key = 'n',      mods = 'LEADER',       action = wezterm.action { ActivateTabRelative = 1 } },
  { key = 'n',      mods = 'LEADER|CTRL',  action = wezterm.action { ActivateTabRelative = 1 } },
  { key = 'p',      mods = 'LEADER',       action = wezterm.action { ActivateTabRelative = -1 } },
  { key = 'h',      mods = 'LEADER',       action = wezterm.action { ActivatePaneDirection = "Left" } },
  { key = 'j',      mods = 'LEADER',       action = wezterm.action { ActivatePaneDirection = "Down" } },
  { key = 'k',      mods = 'LEADER',       action = wezterm.action { ActivatePaneDirection = "Up" } },
  { key = 'l',      mods = 'LEADER',       action = wezterm.action { ActivatePaneDirection = "Right" } },
  { key = 'H',      mods = 'LEADER|SHIFT', action = wezterm.action.ActivateTab(0) },
  { key = 'L',      mods = 'LEADER|SHIFT', action = wezterm.action.ActivateTab(-1) },
  { key = 'x',      mods = 'LEADER',       action = wezterm.action { CloseCurrentPane = { confirm = true } } },
  { key = 'g',      mods = 'LEADER',       action = wezterm.action.ShowLauncherArgs { flags = 'FUZZY|LAUNCH_MENU_ITEMS' } },
  { key = ' ',      mods = 'LEADER',       action = wezterm.action.ShowLauncherArgs { flags = 'FUZZY|COMMANDS' } },
  {
    key = 'q',
    mods = 'LEADER',
    action = wezterm.action_callback(function(win, pane)
      local tab = pane:move_to_new_tab()
      tab:activate()
    end)
  },
  {
    key = 'u',
    mods = 'LEADER',
    action = wezterm.action.RotatePanes 'Clockwise',
  },
  {
    key = 'U',
    mods = 'LEADER|SHIFT',
    action = wezterm.action { PaneSelect = { mode = "SwapWithActiveKeepFocus" } },
  },
  {
    key = 'm',
    mods = 'LEADER',
    action = wezterm.action_callback(function(win, cur_pane)
      local choices = {}
      local cur_tab_id = cur_pane:tab():tab_id()
      
      local tabs_with_info = win:mux_window():tabs_with_info()
      for _, tab_info in ipairs(tabs_with_info) do
        local tab = tab_info.tab
        if tab:tab_id() ~= cur_tab_id then
          local panes_with_info = tab:panes_with_info()
          for _, pane_info in ipairs(panes_with_info) do
            local pane = pane_info.pane
            table.insert(choices, { label = tostring(tab_info.index + 1) .. '-' .. tostring(pane_info.index + 1) .. ':' .. basename(pane:get_foreground_process_info().executable), id = tostring(pane:pane_id()) })
          end
        end
      end
      wezterm.log_info(choices)
      
      -- win:perform_action(
      --   wezterm.action.PaneSelect {
      --     alphabet = '1234567890',
      --     -- show_pane_ids = true
      --   },
      --   cur_pane
      -- )
      win:perform_action(
        wezterm.action.InputSelector {
          action = wezterm.action_callback(function(window, cur_pane, id, label, pane_id)
            if not id and not label then
              wezterm.log_info 'cancelled'
            else
              local wezterm_path
              if is_win then
                wezterm_path = 'wezterm.exe'
              else
                wezterm_path = '/opt/homebrew/bin/wezterm'
              end
              wezterm.run_child_process { wezterm_path, 'cli', 'split-pane', '--move-pane-id', id, '--horizontal' }
            end
          end),
          title = 'choose pane',
          choices = choices,
          alphabet = 'abcdefghijk',
        },
        cur_pane
      )
    end)
  },
  {
    key = 'w',
    mods = 'LEADER',
    action = wezterm.action_callback(function(win, pane)
      local items = {}
      local mux_win = win:mux_window()
      for _, tab_info in ipairs(mux_win:tabs_with_info()) do
        local tab = tab_info.tab
        local tab_title = tab:get_title()
        local panes = {}
        local active_pane_id = nil
        local active_name = ''
        local active_cwd = ''
        local tw, th = 0, 0
        local only_picker = true
        for _, pane_info in ipairs(tab:panes_with_info()) do
          local p = pane_info.pane
          local is_pick = false
          local ok, proc = pcall(function() return p:get_foreground_process_info() end)
          if ok and proc and proc.argv then
            for _, a in ipairs(proc.argv) do
              if tostring(a):find('wz%-pick%.py') then
                is_pick = true
                break
              end
            end
          end
          if not is_pick then
            only_picker = false
            local preview = ''
            local okp, txt = pcall(function() return p:get_lines_as_escapes() end)
            if okp and txt then
              preview = txt
            end
            tw = math.max(tw, pane_info.left + pane_info.width)
            th = math.max(th, pane_info.top + pane_info.height)
            table.insert(panes, {
              pane_id = p:pane_id(),
              left = pane_info.left,
              top = pane_info.top,
              width = pane_info.width,
              height = pane_info.height,
              is_active = pane_info.is_active,
              preview = preview,
            })
            if pane_info.is_active then
              active_pane_id = p:pane_id()
              active_name = (tab_title and #tab_title > 0) and tab_title or p:get_title()
              local d = p:get_current_working_dir()
              if d then
                if type(d) == 'table' and d.file_path then
                  active_cwd = d.file_path
                else
                  active_cwd = tostring(d):gsub('^file://[^/]*', '')
                end
              end
            end
          end
        end
        if not only_picker and #panes > 0 then
          if not active_pane_id then
            active_pane_id = panes[1].pane_id
            active_name = (tab_title and #tab_title > 0) and tab_title or ''
          end
          table.insert(items, {
            tab_id = tab_info.index,
            active = tab_info.is_active,
            name = active_name,
            cwd = active_cwd,
            active_pane_id = active_pane_id,
            tw = tw,
            th = th,
            panes = panes,
          })
        end
      end
      local tab = mux_win:spawn_tab {
        args = {
          'python3',
          '-S',
          wezterm.config_dir .. '/tabpick.py',
          wezterm.json_encode(items),
        },
      }
      tab:set_title('__tabpick__')
    end)
  },
  { key = 'Q',      mods = 'LEADER',       action = wezterm.action_callback(function(win, pane) pane:move_to_new_window() end) },
  { key = 'r',      mods = 'LEADER',       action = wezterm.action.ReloadConfiguration },
  { key = '0',      mods = 'LEADER',       action = wezterm.action.ShowDebugOverlay },
  { key = 't',      mods = 'ALT',          action = wezterm.action { SpawnTab = "DefaultDomain" } },
  { key = 't',      mods = 'CMD',          action = wezterm.action { SpawnTab = "DefaultDomain" } },
  { key = '%',      mods = 'LEADER|SHIFT', action = wezterm.action.SplitHorizontal { domain = 'CurrentPaneDomain' } },
  { key = '"',      mods = 'LEADER|SHIFT', action = wezterm.action.SplitVertical { domain = 'CurrentPaneDomain' } },
  { key = 'b',      mods = 'LEADER|CTRL',  action = wezterm.action.SendKey { key = 'b', mods = 'CTRL' } },
  { key = 'Escape', mods = 'LEADER',       action = wezterm.action.ActivateCopyMode },
  { key = 'i',      mods = 'CMD',          action = wezterm.action.SendKey { key = 'i', mods = 'ALT' } },
  { key = 'n',      mods = 'CMD',          action = wezterm.action.SendKey { key = 'n', mods = 'ALT' } },
}
for i = 1, 9 do
  table.insert(config.keys, { key = tostring(i), mods = 'LEADER', action = wezterm.action.ActivateTab(i - 1) })
end

local copy_mode = wezterm.gui.default_key_tables().copy_mode
table.insert(copy_mode, { key = 'L', mods = 'NONE', action = wezterm.action.CopyMode 'MoveToEndOfLineContent' })
table.insert(copy_mode, { key = 'H', mods = 'NONE', action = wezterm.action.CopyMode 'MoveToStartOfLineContent' })
config.key_tables = { copy_mode = copy_mode }

config.ssh_domains = {
  {
    name = 'raider',
    remote_address = 'raider.665665.xyz',
    multiplexing = 'None'
  },
}
config.ssh_backend = 'Ssh2'

local tssh = (function()
  if is_mac then
    return 'tssh'
  elseif is_win then
    return '/mnt/c/Users/lu5je0/scoop/shims/tssh.exe'
  elseif is_linux then
    return 'tssh'
  end
end)()
config.launch_menu = {}
local launch_menu = {
  {
    label = "raider-mux",
    domain = { DomainName = "raider" }
  },
  {
    label = 'raider-tssh',
    args = { tssh, 'raider.665665.xyz' },
  },
  {
    args = { 'wsl' },
    type = 'win',
  },
  {
    args = { '/mnt/c/Windows/System32/cmd.exe' },
    label = 'cmd',
    type = 'win',
  },
  {
    args = { '/mnt/c/Windows/SysWOW64/WindowsPowerShell/v1.0/powershell.exe' },
    label = 'powershell',
    type = 'win',
  }
}
for _, launch in ipairs(launch_menu) do
  if not launch.type then
    table.insert(config.launch_menu, launch)
  elseif launch.type == 'win' and is_win then
    table.insert(config.launch_menu, launch)
  elseif launch.type == 'mac' and is_win then
    table.insert(config.launch_menu, launch)
  end
  launch.type = nil
end

-- config.skip_close_confirmation_for_processes_named = {
--   'bash',
--   'sh',
--   'zsh',
--   'fish',
--   'tmux',
--   'nu',
--   'cmd.exe',
--   'pwsh.exe',
--   'powershell.exe',
--   'wsl.exe',
--   'wsl',
-- }
config.window_close_confirmation = 'NeverPrompt'

wezterm.on('gui-startup', function(cmd)
  if is_win then
    local function wsl_path(win_path)
      if not win_path then
        return win_path
      end

      -- 将反斜杠替换为斜杠
      local path = win_path:gsub("\\", "/")

      -- 提取驱动器号并转换为小写
      local drive, rest_of_path = path:match("^(%a):[/\\](.*)")
      if not drive then
        return win_path
      end

      -- 构建 WSL 路径
      return "/mnt/" .. drive:lower() .. "/" .. rest_of_path
    end
    
    local cwd = cmd and cmd.cwd or nil
    mux.spawn_window { width = 116, height = 43, cwd = wsl_path(cwd) }
    wezterm.sleep_ms(400)
    wezterm.run_child_process { "C:\\Program Files\\AutoHotkey\\v2\\AutoHotkey64.exe", "C:\\Users\\lu5je0\\.dotfiles\\win\\ahk\\wezterm\\resize.ahk" }
  elseif is_mac then
    mux.spawn_window { width = 120, height = 44 }
  end
end)

if is_mac then
  config.set_environment_variables = {
    PATH = '/opt/homebrew/bin:' .. os.getenv('PATH')
  }
  -- kitty协议增强
  config.set_environment_variables = config.set_environment_variables or {}
  config.set_environment_variables.WEZTERM_UNICODE_PLACEHOLDER = '1'
end

if is_win then
  config.set_environment_variables = {
    PATH = 'C:\\Program Files\\WezTerm:' .. os.getenv('PATH')
  }
  config.default_domain = "WSL:Debian"
end

-- This function returns the suggested title for a tab.
-- It prefers the title that was set via `tab:set_title()`
-- or `wezterm cli set-tab-title`, but falls back to the
-- title of the active pane in that tab.
-- local function tab_title(tab_info)
--   local title = tab_info.tab_title
--   -- if the tab title is explicitly set, take that
--   if title and #title > 0 then
--     return title
--   end
--   -- Otherwise, use the title from the active pane
--   -- in that tab
--   return tab_info.active_pane.title
-- end
--
-- local function basename(path)
-- 	return string.gsub(path, "(.*[/\\])(.*)", "%2")
-- end
--
-- wezterm.on(
--   'format-tab-title',
--   function(tab, tabs, panes, config, hover, max_width)
--     local title = tab_title(tab)
--     -- if tab.is_active then
--     --   return {
--     --     { Text = ' ' .. title .. ' ' },
--     --   }
--     -- end
--     return (tab.tab_index + 1) .. ": " .. title .. "(" .. basename(tab.active_pane.foreground_process_name) .. ")"
--   end
-- )

local TAB_TITLE_MAX_LENGTH = 13

-- Titles matching these patterns are shown untruncated,
-- e.g. tmux's set-titles-string "S:#S ..." status-style title.
local TAB_TITLE_NO_TRUNCATE = {
  '^S:',
}

wezterm.on('format-tab-title', function(tab, tabs, panes, config, hover, max_width)
  local title = tab.tab_title
  if title == '__tabpick__' then
    return ' '
  end
  if not title or #title == 0 then
    title = tab.active_pane.title
  end

  for _, pat in ipairs(TAB_TITLE_NO_TRUNCATE) do
    if title:find(pat) then
      return ' ' .. title .. ' '
    end
  end

  -- Truncate by display cells with wezterm.truncate_right: byte-wise sub()
  -- can split a multi-byte UTF-8 char, and the invalid string makes the
  -- callback fail, falling back to the default (unformatted) tab title.
  local truncated = wezterm.truncate_right(title, TAB_TITLE_MAX_LENGTH)
  if truncated ~= title then
    title = truncated .. '\u{2026}'
  end

  return ' ' .. title .. ' '
end)

local tui_bridge_path = (function()
  if is_mac then
    for directory in ((os.getenv('PATH') or '') .. ':/run/current-system/sw/bin'):gmatch('[^:]+') do
      local candidate = directory .. '/tui-bridge'
      local binary = io.open(candidate, 'rb')
      if binary then
        binary:close()
        return candidate
      end
    end
  end
  local home = os.getenv("USERPROFILE") or os.getenv("HOME")
  if not home then
    return nil
  end

  if is_mac or is_win then
    return home .. "/.local/bin/tui-bridge"
  end
end)()

local tui_bridge_pipes = {}
local tui_bridge_ime_saved = {}
local tui_bridge_verified = false
local tui_bridge_warned = false
local tui_bridge_wsl_resolved = false

local function tui_bridge_ready()
  if tui_bridge_verified then return true end
  if is_win and not tui_bridge_wsl_resolved then
    -- Neovim runs inside WSL; use that installation through its Windows path.
    local distro = config.default_domain:match('^WSL:(.+)$')
    local ok, stdout = wezterm.run_child_process {
      'wsl.exe', '--distribution', distro, '--exec', 'sh', '-c',
      'wslpath -w "$HOME/.local/bin/tui-bridge"',
    }
    if ok then
      tui_bridge_path = stdout:match('^%s*(.-)%s*$')
      tui_bridge_wsl_resolved = true
    end
  end
  local home = os.getenv('USERPROFILE') or os.getenv('HOME')
  local version_file = home and io.open(home .. '/.dotfiles/module/tui-bridge/VERSION', 'r')
  local version = version_file and version_file:read('*l')
  if version_file then version_file:close() end
  local binary = tui_bridge_path and io.open(tui_bridge_path, 'rb')
  if binary then
    binary:close()
    local ok, stdout = wezterm.run_child_process { tui_bridge_path, '--version' }
    tui_bridge_verified = ok and version and stdout:match('^%s*(.-)%s*$') == version
  end
  if not tui_bridge_verified and not tui_bridge_warned then
    tui_bridge_warned = true
    wezterm.log_warn('tui-bridge 未安装或版本不匹配，请在 Neovim 中使用 tui-bridge 后端自动安装，或执行 :TuiBridgeInstall 重试')
  end
  return tui_bridge_verified
end

wezterm.on('user-var-changed', function(window, pane, name, value)
  if name == 'tabpick_close' then
    -- kill the tab that owns the given pane, keep the picker running
    local ok, target = pcall(function() return wezterm.mux.get_pane(tonumber(value)) end)
    if ok and target then
      window:perform_action(wezterm.action.CloseCurrentTab { confirm = false }, target)
    end
    return
  end
  if name == 'tabpick_select' then
    -- close the picker tab first (pane is the picker pane that emitted the var)
    window:perform_action(wezterm.action.CloseCurrentTab { confirm = false }, pane)
    if value ~= 'cancel' then
      local ok, target = pcall(function() return wezterm.mux.get_pane(tonumber(value)) end)
      if ok and target then
        pcall(function() target:tab():activate() end)
        target:activate()
      end
    end
    return
  end
  if not tui_bridge_path then
    return
  end
  if name == 'tui-bridge' then
    if not tui_bridge_ready() then return end
    if is_mac then
      -- WezTerm Lua has no Unix socket API. nc only forwards IME commands.
      -- Give each pane its own connection so restore state stays local.
      local ok, req = pcall(wezterm.json_parse, value)
      if not ok or type(req) ~= 'table' or req.module ~= 'ime'
          or (req.method ~= 'normal' and req.method ~= 'insert') then return end
      local id = pane:pane_id()
      local pipe = tui_bridge_pipes[id]
      if not pipe then
        for key, old in pairs(tui_bridge_pipes) do
          local found, target = pcall(wezterm.mux.get_pane, key)
          if not found or not target then
            old:close()
            tui_bridge_pipes[key] = nil
          end
        end
        if not wezterm.run_child_process { tui_bridge_path, '--ensure' } then return end
        pipe = io.popen('exec /usr/bin/nc -U "$HOME/.local/state/tui-bridge/socket" >/dev/null', 'w')
        tui_bridge_pipes[id] = pipe
      end
      local line = '{"id":1,"module":"ime","method":"' .. req.method .. '","params":{}}\n'
      if pipe and not (pipe:write(line) and pipe:flush()) then
        pipe:close()
        tui_bridge_pipes[id] = nil
      end
    elseif is_win then
      -- Single-shot `-j` per OSC (no console flash, unlike io.popen). The
      -- per-process saved state is lost between calls, so we hold it here in
      -- the long-lived WezTerm Lua process, keyed by pane so SSH sessions
      -- don't clobber each other.
      local ok_req, req = pcall(wezterm.json_parse, value)
      local pane_id = pane and pane:pane_id() or 0
      if ok_req and type(req) == 'table' and req.module == 'ime' and req.method == 'normal' then
        local ok, stdout = wezterm.run_child_process { tui_bridge_path, '-j', value }
        if ok and stdout then
          local ok_resp, resp = pcall(wezterm.json_parse, stdout)
          if ok_resp and type(resp) == 'table' and resp.ok and resp.result and resp.result.state then
            tui_bridge_ime_saved[pane_id] = resp.result.state
          end
        end
      elseif ok_req and type(req) == 'table' and req.module == 'ime' and req.method == 'insert' then
        local restore = tui_bridge_ime_saved[pane_id]
        if restore then
          req.params = req.params or {}
          req.params.restore = restore
          value = wezterm.json_encode(req)
        end
        wezterm.run_child_process { tui_bridge_path, '-j', value }
      else
        wezterm.run_child_process { tui_bridge_path, '-j', value }
      end
    end
  end
end)

-- if is_mac then
--   wezterm.on('window-resized', function(window, pane)
--     local screens = wezterm.gui.screens()
--     local on_main = screens.active.name == screens.main.name
--     local overrides = window:get_config_overrides() or {}
--     local target = on_main and 15 or 14.5
--     print(target)
--     if overrides.font_size ~= target then
--       overrides.font_size = target
--       window:set_config_overrides(overrides)
--     end
--   end)
-- end

return config
