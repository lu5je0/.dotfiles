{ gnome-shell }:

gnome-shell.overrideAttrs (oldAttrs: {
  # 无屏启动时，GDM 可能在 showDialog() 设置 _isLocked 前就经历息屏和唤醒。
  # 此时 deactivate() 会移走登录框，随后在 greeter 分支提前返回，留下两层黑色遮罩。
  # 唤醒时直接识别 GDM 会话，沿用登录界面正常清除遮罩的路径。
  patches = (oldAttrs.patches or [ ]) ++ [ ./gdm-first-monitor.patch ];
})
