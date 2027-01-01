{ pkgs, package }:
let
  # Isolated Nix builders have one synthetic user and no logind.
  grd = package.overrideAttrs (old: {
    postPatch = old.postPatch + ''
      # Simulate the OS values reported to GRD. Observe what the FreeRDP
      # client actually requests on its second connection.
      sed -i '/^grd_session_rdp_send_server_redirection (/,/^}/{
        /g_assert (routing_token);/i\  if (g_file_test ("ios", G_FILE_TEST_EXISTS)) os_major_type = OSMAJORTYPE_IOS;\n  if (g_file_test ("android", G_FILE_TEST_EXISTS)) os_major_type = OSMAJORTYPE_ANDROID;\n  if (g_file_test ("unspecified", G_FILE_TEST_EXISTS)) os_major_type = OSMAJORTYPE_UNSPECIFIED;
      }' src/grd-session-rdp.c
      sed -i '/remote_client->socket_connection = g_object_ref (connection);/a\  g_file_set_contents ("redirect-mode", requested_rdstls ? "rdstls" : "nla", -1, NULL);' src/grd-daemon-system.c
      # Simulate a client that fails the second login after passing PAM.
      sed -i '/^rdp_peer_logon (/,/^}/s/^    return TRUE;$/    return !g_file_test ("reject-redirect", G_FILE_TEST_EXISTS);/' src/grd-session-rdp.c
      substituteInPlace src/pam-login.h \
        --replace-fail '/run/gnome-rdp-pam.sock' 'pam.sock' \
        --replace-fail 'g_credentials_get_unix_user (peer, NULL) != 0' 'g_credentials_get_unix_user (peer, NULL) != getuid ()'
      substituteInPlace src/grd-daemon-system.c --replace-fail 'getpwnam (PAM_ACCOUNT)' 'getpwuid (getuid ())'
      sed -i '/^local_desktop_id (uid_t uid)/{n;a\  return g_file_test ("local-seat", G_FILE_TEST_EXISTS) ? g_strdup ("t42") : NULL;
      }' src/single-port.h
      sed -i '/^grd_get_session_id_from_uid (uid_t uid)/{n;a\  return g_strdup ("t42");
      }' src/grd-daemon-utils.c
      substituteInPlace src/rdp-pam.c \
        --replace-fail 'pam_start ("gnome-rdp", ACCOUNT, conv, &pam)' 'pam_start_confdir ("gnome-rdp", ACCOUNT, conv, getenv ("TEST_PAM"), &pam)' \
        --replace-fail 'geteuid () != 0 || !isatty (STDIN_FILENO) ||' ' ' \
        --replace-fail 'getpwnam (ACCOUNT)' 'getpwuid (getuid ())'
      sed -i '/^trusted_caller (int fd)/{n;a\  return 1;
      }
      /^eligible_session (const char \*id, uid_t uid)/{n;a\  return strcmp (id, "t42") == 0;
      }' src/rdp-pam.c
    '';
  });
in
pkgs.runCommand "gnome-rdp-pam-test"
  {
    nativeBuildInputs = [
      pkgs.dbus
      pkgs.gjs
      pkgs.python3
      pkgs.openssl
      pkgs.glib
      pkgs.freerdp
      pkgs.xvfb-run
    ];
  }
  ''
      export HOME=$PWD XDG_RUNTIME_DIR=$PWD/run XDG_DATA_HOME=$PWD/data XDG_CONFIG_HOME=$PWD/config GSETTINGS_BACKEND=keyfile
      mkdir -p run data/gnome-remote-desktop config
      chmod 700 run
      export GRD=${grd}/libexec/gnome-remote-desktop-daemon
      openssl req -x509 -newkey rsa:2048 -nodes -subj "/CN=login" -keyout login.key -out login.crt -days 1 2>/dev/null
      printf "[RDP]\nenabled=true\ntls-cert=$PWD/login.crt\ntls-key=$PWD/login.key\n" >data/gnome-remote-desktop/grd.conf
      mkdir -p config/glib-2.0/settings
      printf "[org/gnome/desktop/remote-desktop/rdp]\nenable=true\nview-only=false\n" > config/glib-2.0/settings/keyfile
      cp ${./test-login.js} test-login.js
      export TEST_PAM=$PWD/pam GRD_HELPERS=${grd}/libexec
      mkdir pam
      cat > verify <<SCRIPT
    #!${pkgs.python3}/bin/python3
    import sys, pathlib
    pathlib.Path('$PWD/pam-called').touch()
    sys.exit(sys.stdin.buffer.read().rstrip(b'\\0') != pathlib.Path('$PWD/current').read_bytes())
    SCRIPT
      chmod 700 verify
      cat > pam/gnome-rdp <<PAM
    auth required ${pkgs.pam}/lib/security/pam_exec.so expose_authtok $PWD/verify
    account required ${pkgs.pam}/lib/security/pam_permit.so
    session required ${pkgs.pam}/lib/security/pam_permit.so
    PAM
      timeout 75 xvfb-run -a dbus-run-session --config-file=${pkgs.dbus}/share/dbus-1/session.conf -- python3 ${./test-login.py}
      touch $out
  ''
