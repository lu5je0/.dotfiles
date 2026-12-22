{ gnome-shell }:

gnome-shell.overrideAttrs (oldAttrs: {
  # GDM 无屏启动时可能先息屏再创建登录框，需在 ScreenShield 构造时初始化锁定状态。
  # GNOME Shell 包含上游 !4617 的修复后可移除此补丁。
  patches = (oldAttrs.patches or [ ]) ++ [ ./gdm-first-monitor.patch ];
})
