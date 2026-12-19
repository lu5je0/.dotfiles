{ gtk-frdp }:

# 按画布像素请求 RDP 分辨率，Windows 桌面缩放单独匹配本地界面比例。
gtk-frdp.overrideAttrs (old: {
  patches = (old.patches or [ ]) ++ [ ./native-resolution.patch ];
})
