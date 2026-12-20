{ localPkgs, ... }:

{
  launchd.agents.panel-stats.serviceConfig = {
    ProgramArguments = [
      "${localPkgs.panel-stats}/bin/panel-stats"
      "--login"
    ];
    LimitLoadToSessionType = "Aqua";
    RunAtLoad = true;
  };
}
