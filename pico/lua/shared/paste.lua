local pico = require("pico")

-- 只处理剪贴板里的原始图片。命令在本机执行，成功后才会上传。
local function tiff_to_png(mime)
    if jit.os ~= "OSX" or mime ~= "image/tiff" then return end
    return {
        mime = "image/png",
        command = { "/usr/bin/sips", "-s", "format", "png", "{input}", "--out", "{output}" },
    }
end

local function paste(pane, clipboard)
    if clipboard:has_text() then
        return pane:paste(clipboard:text())
    end
    if clipboard:has_files() or clipboard:has_image() then
        return pane:prepare_files(function(path_text)
            pane:paste(path_text)
        end, { image_filter = tiff_to_png })
    end
    return pico.pass
end

return paste
