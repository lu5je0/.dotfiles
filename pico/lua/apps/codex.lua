local pico = require("pico")
local paste = require("shared.paste")

local function is_codex(pane)
    return pane:app() == "codex"
end

if jit.os == "Linux" then
    pico.scroll.set_speed(4, { when = is_codex })
end

pico.paste.set_handler(paste, { when = is_codex })
pico.keymap.set("ctrl+v", function(pane)
    pane:paste_clipboard()
end, { when = is_codex, desc = "粘贴文本或文件路径" })
