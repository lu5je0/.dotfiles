local pico = require("pico")
local paste = require("shared.paste")

local function is_zsh(pane)
    return pane:app() == "zsh"
end

pico.paste.set_handler(paste, { when = is_zsh })
pico.keymap.set("ctrl+v", function(pane)
    pane:paste_clipboard()
end, { when = is_zsh, desc = "粘贴文本或文件路径" })
