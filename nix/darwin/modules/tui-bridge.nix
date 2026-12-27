{ localPkgs, ... }:

{
  # 首次使用时由 tui-bridge --ensure 请求 launchd 启动当前用户的唯一实例。
  launchd.agents.tui-bridge.serviceConfig = {
    Label = "org.nixos.tui-bridge";
    ProgramArguments = [
      "${localPkgs.tui-bridge}/bin/tui-bridge"
      "--serve-local"
    ];
    LimitLoadToSessionType = "Aqua";
    RunAtLoad = false;
  };
}
