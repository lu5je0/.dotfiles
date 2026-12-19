# QuickRDP

QuickRDP 调用 `sdl-freerdp` 连接远程桌面。本包默认使用 Wayland。

## 4K 全屏、175% 缩放与双向剪贴板

选中连接并按 `F2`，将下面一行填入 **Extra FreeRDP options**，保存后重新连接。

```text
+f +dynamic-resolution /size:3840x2160 /scale-desktop:175 /scale-device:100 /clipboard:direction-to:all,files-to:all
```

这组参数请求以 3840 × 2160 全屏启动，Windows 桌面缩放为 175%。切换到窗口模式后，远程分辨率随窗口大小调整。剪贴板允许双向复制文字、图片和文件。
