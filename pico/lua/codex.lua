local pico = require("pico")
local clipboard = pico.clipboard

local function paste(pane)
    if clipboard.has_text() then
        return pane:paste(clipboard.text())
    end
    if not clipboard.has_files then
        error("文件粘贴需要新版 Pico 桌面端")
    end
    if clipboard.has_files() or clipboard.has_image() then
        -- 只向发起粘贴的分屏写入路径文本，不执行命令。
        return pane:prepare_files(function(path_text)
            pane:paste(path_text)
        end)
    end
    return pico.pass
end

for _, app in ipairs({ "zsh", "codex" }) do
    pico.keymap.set("ctrl+v", paste, { app = app, desc = "粘贴文本或文件路径" })
    pico.keymap.set("ctrl+v", function(pane)
        -- 普通 ssh 没有可复用的连接，交给程序自己处理。
        if not pane:is_ssh() then return pico.pass end
        return paste(pane)
    end, { app = "remote-" .. app, desc = "粘贴到远端" })
end
