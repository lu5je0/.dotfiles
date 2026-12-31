local pico = require("pico")
local paste = require("shared.paste")

local function is_pi(pane)
    return pane:app() == "pi"
end

if jit.os == "Linux" then
    pico.scroll.set_speed(4, { when = is_pi })
end

pico.paste.set_handler(paste, { when = is_pi })
pico.keymap.set("ctrl+v", function(pane)
    pane:paste_clipboard()
end, { when = is_pi, desc = "粘贴文本或文件路径" })
