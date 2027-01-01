{
  config,
  lib,
  pkgs,
  ...
}:

let
  loginTool = pkgs.writeShellApplication {
    name = "gnome-rdp-login";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.systemd
    ];
    text = ''
      usage() {
        if (( $# )); then
          echo "Usage: sudo gnome-rdp-login $1"
          case "$1" in
            enroll) echo "Enter lu5je0's current Linux password at the prompt. Repeat after a password change."
                    echo "Remote login can unlock the physical desktop. Enrollment restarts the system RDP service." ;;
            status) echo "Check for an encrypted NLA verifier on disk." ;;
            disable) echo "Remove the verifier and restart RDP using separate GNOME credentials."
                     echo "Reconnecting to a locked local desktop will require enrollment again." ;;
          esac
          return
        fi
        cat <<'HELP'
      Usage: sudo gnome-rdp-login {enroll|status|disable}

        enroll   Verify lu5je0's Linux password and replace the encrypted NLA verifier.
                 Repeat after changing the Linux password.
        status   Show whether an encrypted verifier is installed.
        disable  Remove the verifier and restore separate GNOME RDP credentials.

      enroll and disable restart the system RDP service and can disconnect clients.
      Use -h or --help with any command for help.
      HELP
      }
      case "''${1-}" in
        -h|--help) usage; exit 0 ;;
        enroll|status|disable) ;;
        *) echo "Expected enroll, status or disable." >&2; usage >&2; exit 2 ;;
      esac
      case "''${2-}" in
        -h|--help) usage "$1"; exit 0 ;;
      esac
      if (( $# != 1 )); then
        echo "Unexpected argument for $1." >&2
        usage "$1" >&2
        exit 2
      fi
      if (( EUID != 0 )); then
        echo "Run sudo gnome-rdp-login $1" >&2
        exit 1
      fi
      umask 077
      store=/etc/credstore.encrypted
      name=gnome-rdp.sam
      case "$1" in
        status)
          if [[ -f "$store/$name" ]]; then
            echo "NLA verifier installed for lu5je0"
          else
            echo "No NLA verifier installed"
          fi
          exit 0 ;;
        enroll)
          if [[ ! -t 0 ]]; then
            echo "Enrollment requires an interactive terminal" >&2
            exit 1
          fi
          mkdir -p "$store"
          tmp=$(mktemp -d "$store/.gnome-rdp.XXXXXXXX")
          trap 'rm -f -- "$tmp/$name"; rmdir -- "$tmp"' EXIT
          ${pkgs.gnome-remote-desktop}/libexec/rdp-enroll |
            systemd-creds encrypt --with-key=host --name="$name" - "$tmp/$name"
          mv -fT "$tmp/$name" "$store/$name" ;;
        disable)
          rm -f -- "$store/$name" ;;
      esac
      systemctl restart gnome-remote-desktop.service
      echo "RDP configuration updated"
    '';
  };
in
{
  # 系统 GRD 保留唯一的 TCP 入口，桌面共享通过本机套接字接收连接。
  nixpkgs.overlays = [
    (_final: prev: {
      gnome-remote-desktop = prev.callPackage ../../pkgs/gnome-remote-desktop {
        inherit (prev) gnome-remote-desktop;
      };
    })
  ];

  services.gnome.gnome-remote-desktop.enable = true;
  systemd.user.services.gnome-remote-desktop = {
    enable = true;
    wantedBy = [ "gnome-session.target" ];
  };

  # workaround: gnome-remote-desktop-settings-entry
  # GNOME 50 的设置仅在 system unit 状态为 enabled/disabled 时显示「远程桌面」入口，
  # NixOS 默认给的是 linked，补 wantedBy 让它变成 enabled
  systemd.services.gnome-remote-desktop = {
    wantedBy = [ "graphical.target" ];
    serviceConfig = {
      LoadCredentialEncrypted = "gnome-rdp.sam";
      LimitCORE = 0;
    };
  };
  systemd.user.services.gnome-remote-desktop-handover.wantedBy = [ "gnome-session.target" ];

  # 只复用 login 的认证和账户策略。实际图形会话由 GDM 管理。
  security.pam.services.gnome-rdp.text = ''
    auth requisite ${config.security.pam.package}/lib/security/pam_nologin.so
    auth substack login
    account include login
    session optional ${pkgs.gnome-keyring}/lib/security/pam_gnome_keyring.so
  '';
  systemd.sockets.gnome-rdp-pam = {
    wantedBy = [ "sockets.target" ];
    socketConfig = {
      ListenStream = "/run/gnome-rdp-pam.sock";
      SocketUser = "gnome-remote-desktop";
      SocketMode = "0600";
      Accept = true;
      MaxConnections = 8;
      RemoveOnStop = true;
    };
  };
  systemd.services."gnome-rdp-pam@" = {
    description = "Authenticate a GNOME RDP connection";
    serviceConfig = {
      ExecStart = "${pkgs.gnome-remote-desktop}/libexec/rdp-pam";
      StandardInput = "socket";
      StandardOutput = "null";
      StandardError = "journal";
      RuntimeMaxSec = 50;
      LimitCORE = 0;
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      RestrictAddressFamilies = [ "AF_UNIX" ];
    };
  };

  # workaround: gnome-remote-login-pkexec-path
  # 「远程登录」开关由 configuration daemon 提权配置，而它的 PATH 里没有
  # /run/wrappers/bin（pkexec 所在），会报 Failed to execute child process "pkexec"
  systemd.services.gnome-remote-desktop-configuration.environment = {
    PATH = lib.mkForce "/run/wrappers/bin";
    SHELL = "/run/current-system/sw/bin/bash";
  };

  services.displayManager.autoLogin.enable = false;
  environment.systemPackages = [ loginTool ];
  system.build.gnome-rdp-login = loginTool;
}
