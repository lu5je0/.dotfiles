{ localPkgs, ... }:

let
  label = "org.nixos.tui-bridge";
in
{
  # 首次使用时由 tui-bridge --ensure 请求 launchd 启动当前用户的唯一实例。
  launchd.agents.tui-bridge.serviceConfig = {
    Label = label;
    ProgramArguments = [
      "${localPkgs.tui-bridge}/bin/tui-bridge"
      "--serve-local"
    ];
    LimitLoadToSessionType = "Aqua";
    RunAtLoad = false;
  };

  # nix-darwin 以 root 执行 load，已登录的 Aqua 会话需要单独注册。
  # 此时 /Library 已更新，/run/current-system 仍指向上一代配置。
  system.activationScripts.postActivation.text = ''
    (
      uid=$(/usr/bin/stat -f %u /dev/console)
      domain="gui/$uid"
      service="$domain/${label}"
      plist="/Library/LaunchAgents/${label}.plist"
      if [[ $uid == 0 ]] || ! launchctl print "$domain" >/dev/null 2>&1; then
        exit 0
      fi

      if launchctl print "$service" >/dev/null 2>&1; then
        if cmp -s "/run/current-system$plist" "$plist"; then
          exit 0
        fi
        launchctl bootout "$service"
      fi
      launchctl bootstrap "$domain" "$plist"
    )
  '';
}
