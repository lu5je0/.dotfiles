local pico = require("pico")
local clipboard = pico.clipboard

-- 只处理剪贴板里的原始图片。命令在本机执行，成功后才会上传。
local function tiff_to_png(mime)
    if jit.os ~= "OSX" or mime ~= "image/tiff" then return end
    return {
        mime = "image/png",
        command = { "/usr/bin/sips", "-s", "format", "png", "{input}", "--out", "{output}" },
    }
end

local function paste(pane)
    if clipboard.has_text() then
        return pane:paste(clipboard.text())
    end
    if not clipboard.has_files then
        error("文件粘贴需要新版 Pico 桌面端")
    end
    if clipboard.has_files() or clipboard.has_image() then
        return pane:prepare_files(function(path_text)
            pane:paste(path_text)
        end, { image_filter = tiff_to_png })
    end
    return pico.pass
end

local function paste_remote(pane)
    -- 显式的 pico ssh 或保存的服务器可以复用连接。普通 ssh 留给程序处理。
    if not pane:is_ssh() then return pico.pass end
    return paste(pane)
end

for _, app in ipairs({ "zsh", "codex" }) do
    pico.keymap.set("ctrl+v", paste, { app = app, desc = "粘贴文本或文件路径" })
    pico.keymap.set("ctrl+v", paste_remote, { app = "remote-" .. app, desc = "粘贴到远端" })
end
