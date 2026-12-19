{ gtk-frdp }:

# 用实际缩放比例换算 RDP 分辨率，Windows 桌面缩放取最接近的支持档位。
gtk-frdp.overrideAttrs (old: {
  patches = (old.patches or [ ]) ++ [ ./native-resolution.patch ];
})
