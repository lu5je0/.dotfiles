---@diagnostic disable: undefined-global

hs.hotkey.bind({ "ctrl", "option" }, "R", function()
  hs.reload()
end)

local config_path = os.getenv("HOME") .. "/.dotfiles/wm/layout.jsonc"

-- layout.jsonc 里 rules 先按 os 分类：rules[OS] + rules.common（所有 os 共用的兜底）
local OS = "macos"

-- 剥离 JSONC 注释（// 与 /* */），字符串字面量内的原样保留
local function strip_comments(text)
  local out = {}
  local i, n = 1, #text
  while i <= n do
    local c = text:sub(i, i)
    if c == '"' then
      local j = i
      i = i + 1
      while i <= n do
        local d = text:sub(i, i)
        if d == "\\" then
          i = i + 2
        elseif d == '"' then
          i = i + 1
          break
        else
          i = i + 1
        end
      end
      out[#out + 1] = text:sub(j, i - 1)
    elseif c == "/" and i < n and text:sub(i + 1, i + 1) == "/" then
      local e = text:find("\n", i + 2, true)
      i = e or (n + 1)
    elseif c == "/" and i < n and text:sub(i + 1, i + 1) == "*" then
      local e = text:find("*/", i + 2, true)
      i = e and (e + 2) or (n + 1)
    else
      out[#out + 1] = c
      i = i + 1
    end
  end
  return table.concat(out)
end

local function read_config()
  local f = io.open(config_path, "r")
  if not f then
    return nil, "无法打开 " .. config_path
  end
  local text = f:read("*a")
  f:close()
  local ok, config, err = pcall(hs.json.decode, strip_comments(text))
  if not ok then
    return nil, tostring(config)
  end
  if not config then
    return nil, tostring(err)
  end
  return config
end

-- spec: 数字表示绝对像素; {ratio, offset} 表示 max_dim * ratio + offset
local function resolve_dim(spec, max_dim)
  if type(spec) == "number" then
    return spec
  end
  return max_dim * (spec.ratio or 1) + (spec.offset or 0)
end

-- spec: {align, offset}，返回相对可用区原点的坐标；align 缺省 center
local function align_pos(axis, spec, size, max_dim)
  local align = spec.align or "center"
  local offset = spec.offset or 0
  if axis == "x" then
    if align == "left" then
      return offset
    elseif align == "right" then
      return max_dim - size - offset
    end
  else
    if align == "top" then
      return offset
    elseif align == "bottom" then
      return max_dim - size - offset
    end
  end
  return (max_dim - size) / 2 + offset
end

-- 字段可为字符串或数组，缺省即通配
local function field_matches(spec, value)
  if spec == nil then
    return true
  end
  if type(spec) == "string" then
    return spec == value
  end
  for _, item in ipairs(spec) do
    if item == value then
      return true
    end
  end
  return false
end

-- host 匹配本机名；macOS 的 shell 主机名与「电脑名称」常不一致，二者任一命中即可
local HOST_NAMES = {}
do
  local ok, out = pcall(hs.execute, "hostname -s")
  if ok and out and out ~= "" then
    HOST_NAMES[(out:gsub("%s+$", ""))] = true
  end
  local localized = hs.host.localizedName()
  if localized then
    HOST_NAMES[localized] = true
  end
end

local function host_matches(spec)
  if spec == nil then
    return true
  end
  if type(spec) == "string" then
    return HOST_NAMES[spec] == true
  end
  for _, item in ipairs(spec) do
    if HOST_NAMES[item] then
      return true
    end
  end
  return false
end

local function rule_matches(rule, wm, app, screen)
  return field_matches(rule.wm, wm)
    and field_matches(rule.app, app)
    and field_matches(rule.screen, screen)
    and host_matches(rule.host)
end

-- 取本机 os 的规则列表：rules[OS] 在前、rules.common 在后；也兼容旧的扁平数组写法
local function rules_for(config)
  local rules = config.rules
  if type(rules) ~= "table" then
    return {}
  end
  if rules[1] ~= nil then
    return rules
  end
  local list = {}
  for _, group in ipairs({ rules[OS], rules.common }) do
    for _, rule in ipairs(group or {}) do
      list[#list + 1] = rule
    end
  end
  return list
end

-- 快捷键与切屏时的尺寸反查共用同一份结果。x/y 只控制位置。
local function resolve_grid_size(entry, grid)
  if entry.cols == nil and entry.rows == nil then
    return entry
  end
  return {
    w = math.ceil(grid.base_width + entry.cols * grid.width),
    h = math.ceil(grid.base_height + entry.rows * grid.height),
    x = entry.x,
    y = entry.y,
  }
end

-- rules 从前往后，取第一条字段全匹配、且 size 提供 modes 中任一 mode 的 size 表
local function find_size_table(config, wm, app, screen, modes)
  for _, rule in ipairs(rules_for(config)) do
    if rule_matches(rule, wm, app, screen) and rule.size then
      local sizes = {}
      for _, mode in ipairs(modes) do
        if rule.size[mode] then
          sizes[mode] = resolve_grid_size(rule.size[mode], rule.grid)
        end
      end
      if next(sizes) then
        return sizes
      end
    end
  end
  return nil
end

local function find_entry(config, wm, app, screen, mode)
  local size = find_size_table(config, wm, app, screen, { mode })
  return size and size[mode]
end

local function apply_size(win, entry, max, mode)
  local f = win:frame()
  f.w = resolve_dim(entry.w, max.w)
  f.h = resolve_dim(entry.h, max.h)

  if mode == "maximize" then
    f.x, f.y = max.x, max.y
  elseif mode == "halfleft" then
    f.x, f.y = max.x, max.y
  elseif mode == "halfright" then
    f.x, f.y = max.x + max.w / 2, max.y
  else
    f.x = max.x + (entry.x and align_pos("x", entry.x, f.w, max.w) or (max.w - f.w) / 2)
    f.y = max.y + (entry.y and align_pos("y", entry.y, f.h, max.h) or (max.h - f.h) / 2)
  end

  win:setFrame(f, 0)   -- 0 取消动画
end

-- 反查窗口当前处于哪个 mode：把当前尺寸与该屏配置算出的期望尺寸比对（仅 i/j 参与）
-- i/j 的尺寸按屏各自配置，因此切屏时可用它判断「切过去应该复现哪个模式」
local DETECT_MODES = { "center_i", "center_j" }
local SIZE_TOLERANCE = 5 -- px

local function detect_mode(win, size_table, max)
  local f = win:frame()
  for _, mode in ipairs(DETECT_MODES) do
    local spec = size_table[mode]
    if spec then
      local dw = math.abs(f.w - resolve_dim(spec.w, max.w))
      local dh = math.abs(f.h - resolve_dim(spec.h, max.h))
      if dw <= SIZE_TOLERANCE and dh <= SIZE_TOLERANCE then
        return mode
      end
    end
  end
  return nil
end

-- 按 win 当前所在屏幕的配置套用 mode（切屏后需重新查目标屏的配置）
local function apply_mode(win, mode)
  local screen = win:screen()
  if not screen then
    return false
  end

  local app_name = win:application():name()
  local config, err = read_config()
  if not config then
    hs.alert.show("wm/layout.jsonc 解析失败: " .. tostring(err))
    return false
  end

  local screen_type = screen:id() == 1 and "main" or "external"
  local entry = find_entry(config, "hammerspoon", app_name, screen_type, mode)
  if not entry then
    hs.alert.show("wm/layout.jsonc 中未找到 " .. app_name .. " / " .. mode .. " 的配置")
    return false
  end

  apply_size(win, entry, screen:frame(), mode)
  return true
end

local function size_focused_window(mode)
  return function()
    local win = hs.window.focusedWindow()
    if not win then
      return
    end
    print(win:application():name())
    apply_mode(win, mode)
  end
end

-- bind hotkey
hs.hotkey.bind({ "ctrl", "option" }, "J", size_focused_window('center_j'))

hs.hotkey.bind({ "ctrl", "option" }, "H", size_focused_window('halfleft'))
hs.hotkey.bind({ "ctrl", "option" }, "L", size_focused_window('halfright'))
hs.hotkey.bind({ "ctrl", "option" }, "I", size_focused_window('center_i'))
hs.hotkey.bind({ "ctrl", "option" }, "K", size_focused_window('maximize'))

local minimized_others = {}
local restore_raise_timer
hs.hotkey.bind({ "ctrl", "option" }, "O", function()
  if restore_raise_timer then
    restore_raise_timer:stop()
    restore_raise_timer = nil
  end

  local focused = hs.window.focusedWindow()
  local screen = focused and focused:screen()
  local focused_id = focused and focused:id()
  if not screen or not focused_id or not focused:isStandard() then
    return
  end

  local screen_id = screen:id()
  local space = hs.spaces.activeSpaceOnScreen(screen)
  local key = screen_id .. ":" .. (space or "")
  local snapshot = minimized_others[key]
  local visible = {}
  for _, win in ipairs(focused:otherWindowsSameScreen()) do
    local id = win:id()
    if id and id ~= focused_id and win:isStandard() and not win:isFullScreen() and not win:isMinimized() then
      visible[#visible + 1] = { id = id, window = win }
    end
  end

  if #visible == 0 then
    if not snapshot or snapshot.focus ~= focused_id then
      return
    end
    minimized_others[key] = nil
    local restoring, restore_count = {}, 0
    for id, entry in pairs(snapshot.windows) do
      if entry.watcher then
        entry.watcher:stop()
      end
      local win = entry.window
      if win:isMinimized() then
        restoring[id] = true
        restore_count = restore_count + 1
        win:unminimize()
      end
    end
    if restore_count == 0 then
      return
    end

    -- AX 已取消最小化时，WindowServer 可能还没有把窗口重新放回屏幕。
    local deadline = hs.timer.secondsSinceEpoch() + 1
    restore_raise_timer = hs.timer.doEvery(0.05, function()
      local visible_count, anchor_visible = 0, false
      for _, window in ipairs(hs.window.list(false)) do
        local id = window.kCGWindowNumber
        if restoring[id] then
          visible_count = visible_count + 1
        elseif id == focused_id then
          anchor_visible = true
        end
      end
      if visible_count < restore_count and hs.timer.secondsSinceEpoch() < deadline then
        return
      end

      restore_raise_timer:stop()
      restore_raise_timer = nil
      local current = hs.window.focusedWindow()
      local current_id = current and current:id()
      if anchor_visible and (current_id == focused_id or restoring[current_id])
        and hs.spaces.activeSpaceOnScreen(screen) == space then
        focused:focus():raise()
      end
    end)
    return
  end

  local pending = snapshot or { windows = {} }
  pending.focus = focused_id
  minimized_others[key] = pending
  -- 最小化状态可能延迟更新，窗口的屏幕和 Space 以最小化前为准。
  for _, candidate in ipairs(visible) do
    local id, win = candidate.id, candidate.window
    if not pending.windows[id] then
      local watcher = win:newWatcher(function(_, _, current_watcher)
        current_watcher:stop()
        pending.windows[id] = nil
        if not next(pending.windows) and minimized_others[key] == pending then
          minimized_others[key] = nil
        end
      end)
      pending.windows[id] = { window = win, watcher = watcher }
      if watcher then
        local events = hs.uielement.watcher
        watcher:start({ events.windowUnminimized, events.elementDestroyed })
      end
    end
    win:minimize()
  end
end)
hs.hotkey.bind({ "ctrl", "option" }, "S", function()
  local win_win = require('win_win')
  local win = hs.window.focusedWindow()
  if not win then
    return
  end

  local screen = win:screen()
  local max = screen:frame()
  local f = win:frame()
  local width_rate = f.w / max.w

  -- 切屏前按当前尺寸反查 i/j 状态；切屏后用目标屏的配置复现同一模式
  local prev_mode
  local config = read_config()
  if config then
    local app_name = win:application():name()
    local screen_type = screen:id() == 1 and "main" or "external"
    local size_table = find_size_table(config, "hammerspoon", app_name, screen_type, DETECT_MODES)
    if size_table then
      prev_mode = detect_mode(win, size_table, max)
    end
  end

  win_win:moveToScreen("next")

  if prev_mode then
    apply_mode(win, prev_mode)
  elseif width_rate > 0.98 then
    size_focused_window('maximize')()
  end
end)

local function adjacent_space(screen, current, offset)
  local spaces, index = {}
  for _, id in ipairs(hs.spaces.spacesForScreen(screen) or {}) do
    if hs.spaces.spaceType(id) == "user" then
      spaces[#spaces + 1] = id
      if id == current then
        index = #spaces
      end
    end
  end
  if index and #spaces > 1 then
    return spaces[(index - 1 + offset) % #spaces + 1]
  end
end

-- macOS 27 上 hs.spaces.moveWindowToSpace 可能返回成功却没有移窗。
-- 通过 JXA 调用 SkyLight，窗口 ID 必须用原生整数封装。
local function move_to_space(id, target)
  local ok, _, err = hs.osascript.javascript(([[
    const windows = $.NSArray.arrayWithObject($.NSNumber.numberWithUnsignedInt(%d))
    const move = $.NSClassFromString("SLSBridgedMoveWindowsToManagedSpaceOperation")
    move.alloc.initWithWindowsSpaceID(windows, %d).performWithWMBridgeDelegate
  ]]):format(id, target))
  if not ok then
    print("移窗失败", hs.inspect(err))
    hs.alert.show("无法移动窗口到目标桌面")
  end
  return ok
end

local move_timer
local function move_window_and_follow(offset)
  local win = hs.window.focusedWindow()
  if move_timer or not win or not win:isStandard() or win:isFullScreen() then
    return
  end

  local id, screen = win:id(), win:screen()
  local current = screen and hs.spaces.activeSpaceOnScreen(screen)
  local source = id and hs.spaces.windowSpaces(id)
  if not current or not source or #source ~= 1 or source[1] ~= current then
    return
  end
  local target = adjacent_space(screen, current, offset)
  if not target or not move_to_space(id, target) then
    return
  end

  -- 先确认移窗完成再聚焦，等桌面切换结束后才接受下一次按键。
  local deadline = hs.timer.secondsSinceEpoch() + 1.5
  local moved = false
  move_timer = hs.timer.doEvery(0.04, function()
    if not moved then
      local spaces = hs.spaces.windowSpaces(id)
      if spaces and #spaces == 1 and spaces[1] == target then
        moved = true
        win:focus():raise()
      end
    end
    if moved and hs.spaces.activeSpaceOnScreen(screen) == target then
      -- 移走应用的唯一窗口时，切换动画结束后焦点可能落到桌面。
      local focused = hs.window.focusedWindow()
      if not focused or focused:id() ~= id then
        win:focus():raise()
      end
    elseif hs.timer.secondsSinceEpoch() < deadline then
      return
    else
      hs.alert.show(moved and "窗口已移动，未能跟随到目标桌面" or "未能确认窗口已移到目标桌面")
    end
    move_timer:stop()
    move_timer = nil
  end)
end

hs.hotkey.bind({ "ctrl", "option" }, "N", function()
  move_window_and_follow(1)
end)
hs.hotkey.bind({ "ctrl", "option" }, "P", function()
  move_window_and_follow(-1)
end)

-- 切换虚拟桌面：模拟系统默认的 Ctrl+Left/Right
hs.hotkey.bind({ "ctrl", "option" }, "Left", function()
  hs.eventtap.keyStroke({ "ctrl" }, "left")
end)
hs.hotkey.bind({ "ctrl", "option" }, "Right", function()
  hs.eventtap.keyStroke({ "ctrl" }, "right")
end)

-- 禁止粘贴
-- hs.hotkey.bind({ 'cmd', 'shift' }, 'v', function() hs.eventtap.keyStrokes(hs.pasteboard.getContents()) end)

hs.alert.show("配置文件已经重新加载！ ")
