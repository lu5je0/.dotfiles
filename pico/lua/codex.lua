local pico = require("pico")
local clipboard = pico.clipboard

pico.keymap.set("ctrl+v", function(pane)
    if clipboard.has_image() then
        -- 手动 ssh 仍是本地分屏，以目标程序开启的粘贴事件为准。
        if pane:paste_events() then
            return pane:paste_image()
        end
        if pane:is_ssh() then
            error("请在目标机使用 ssh-paste --wrap codex")
        end
        return pico.pass -- 本机 Codex 自己处理图片
    end

    if clipboard.has_text() then
        return pane:paste(clipboard.text())
    end
    return pico.pass
end, { app = "codex", desc = "粘贴剪贴板图片、链接或文本" })
