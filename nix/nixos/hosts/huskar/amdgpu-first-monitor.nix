{ pkgs, ... }:

{
  # 关着显示器开机时，amdgpu 可能在 DP 热插拔前进入运行时挂起，开屏后仍无信号。
  # 只读打开 render 节点可唤醒显卡，让驱动重新检测连接，不需要禁用运行时省电。
  systemd.services.amdgpu-first-monitor = {
    description = "Wake amdgpu while GDM waits for the first monitor";
    wantedBy = [ "graphical.target" ];
    after = [ "display-manager.service" ];
    restartIfChanged = false;
    path = [ pkgs.systemd ];
    serviceConfig = {
      DynamicUser = true;
      SupplementaryGroups = [ "render" ];
      RemainAfterExit = true;
    };
    script = ''
      pci=0000:03:00.0
      gpu=/sys/bus/pci/devices/$pci
      render=/dev/dri/by-path/pci-$pci-render
      greeter=
      next_probe=0

      while true; do
        # 看物理连接状态，避免把正常的 DPMS 息屏当作无屏。发现首屏后本次启动不再探测。
        for connector in "$gpu"/drm/card*/card*-*; do
          [[ "$connector" == */card*-Writeback-* ]] && continue
          [[ -r "$connector/status" ]] || exit 0
          case $(<"$connector/status") in
            disconnected) ;;
            connected)
              echo "Monitor connected at $connector, stopping detection"
              exit 0
              ;;
            *) exit 0 ;;
          esac
        done

        # display-manager 启动后，logind 可能还没有登记 seat0 上的第一个会话。
        session=$(loginctl show-seat seat0 -p ActiveSession --value)
        if [[ -z "$greeter" ]]; then
          if [[ -z "$session" ]]; then
            (( SECONDS < 30 )) || exit 0
            sleep 1
            continue
          fi
          [[ $(loginctl show-session "$session" -p Class --value) == greeter ]] || exit 0
          greeter=$session
        fi
        [[ "$session" == "$greeter" ]] || exit 0

        # 显卡空闲约 5 秒才会再次挂起，两次探测之间留出省电时间。
        if (( SECONDS >= next_probe )) && [[ $(<"$gpu/power/runtime_status") == suspended ]]; then
          if (( next_probe == 0 )); then
            echo "No monitor in GDM session $greeter, probing $render every 15s while suspended"
          fi
          next_probe=$((SECONDS + 15))
          sleep 3 < "$render"
        else
          sleep 1
        fi
      done
    '';
  };
}
