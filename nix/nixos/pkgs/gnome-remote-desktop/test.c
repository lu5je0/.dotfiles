#include "pam-login.h"
#include "single-port.h"
#include <glib/gstdio.h>

static void
test_account (void)
{
  g_assert_true (pam_account_matches ("lu5je0"));
  g_assert_true (pam_account_matches ("arch\\lu5je0"));
  g_assert_true (pam_account_matches (".\\LU5JE0"));
  g_assert_false (pam_account_matches (NULL));
  g_assert_false (pam_account_matches (""));
  g_assert_false (pam_account_matches ("arch\\"));
  g_assert_false (pam_account_matches ("arch\\root"));
  g_assert_false (pam_account_matches ("a\\b\\lu5je0"));
}

static void
test_handoff (void)
{
  g_autoptr (GSocketListener) tcp = g_socket_listener_new ();
  g_autoptr (GInetAddress) addr = g_inet_address_new_loopback (G_SOCKET_FAMILY_IPV4);
  g_autoptr (GSocketAddress) local = g_inet_socket_address_new (addr, 0);
  g_autoptr (GSocketAddress) bound = NULL;
  g_autoptr (GSocketClient) client = g_socket_client_new ();
  g_autoptr (GSocketConnection) remote = NULL;
  g_autoptr (GSocketConnection) original = NULL;
  g_autoptr (GSocketListener) desktop = g_socket_listener_new ();
  g_autoptr (GSocketAddress) address = desktop_address (getuid ());
  g_autoptr (GSocketConnection) channel = NULL;
  g_autoptr (GSocketConnection) received = NULL;
  char data[4];

  g_assert_true (g_socket_listener_add_address (tcp, local, G_SOCKET_TYPE_STREAM,
                                                G_SOCKET_PROTOCOL_DEFAULT, NULL, &bound, NULL));
  remote = g_socket_client_connect (client, G_SOCKET_CONNECTABLE (bound), NULL, NULL);
  g_assert_nonnull (remote);
  original = g_socket_listener_accept (tcp, NULL, NULL, NULL);
  g_assert_cmpint (g_socket_send (g_socket_connection_get_socket (remote),
                                  "test", 4, NULL, NULL), ==, 4);

  /* No desktop available: the system daemon retains the original socket. */
  g_assert_false (send_to_desktop (original, getuid ()));
  g_assert_true (g_socket_listener_add_address (desktop, address, G_SOCKET_TYPE_STREAM,
                                                G_SOCKET_PROTOCOL_DEFAULT, NULL, NULL, NULL));
  g_assert_true (send_to_desktop (original, getuid ()));
  g_clear_object (&original);
  channel = g_socket_listener_accept (desktop, NULL, NULL, NULL);
  g_assert_null (receive_client (channel, getuid () + 1));
  received = receive_client (channel, getuid ());
  g_assert_true (G_IS_TCP_CONNECTION (received));
  g_assert_cmpint (g_socket_receive (g_socket_connection_get_socket (received),
                                    data, sizeof data, NULL, NULL), ==, 4);
  g_assert_cmpmem (data, 4, "test", 4);
  g_assert_cmpint (g_socket_send (g_socket_connection_get_socket (received),
                                  "pong", 4, NULL, NULL), ==, 4);
  g_assert_cmpint (g_socket_receive (g_socket_connection_get_socket (remote),
                                    data, sizeof data, NULL, NULL), ==, 4);
  g_assert_cmpmem (data, 4, "pong", 4);
}

static void
test_monitor (void)
{
  g_assert_cmpint (g_mkdir ("drm", 0700), ==, 0);
  g_assert_false (has_physical_monitor ("drm"));
  g_assert_cmpint (g_mkdir ("drm/card0-DP-1", 0700), ==, 0);
  g_file_set_contents ("drm/card0-DP-1/status", "connected\n", -1, NULL);
  g_file_set_contents ("drm/card0-DP-1/enabled", "disabled\n", -1, NULL);
  g_assert_false (has_physical_monitor ("drm"));
  g_file_set_contents ("drm/card0-DP-1/enabled", "enabled\n", -1, NULL);
  g_assert_true (has_physical_monitor ("drm"));
  g_file_set_contents ("drm/card0-DP-1/status", "disconnected\n", -1, NULL);
  g_assert_false (has_physical_monitor ("drm"));
}

int
main (int argc, char **argv)
{
  if (argc == 2 && g_str_equal (argv[1], "--probe"))
    {
      g_print ("Local desktop: %d, physical monitor: %d\n",
               local_desktop_active (getuid ()), has_physical_monitor ("/sys/class/drm"));
      return 0;
    }
  g_test_init (&argc, &argv, NULL);
  g_test_add_func ("/gnome/rdp/account", test_account);
  g_test_add_func ("/gnome/rdp/handoff", test_handoff);
  g_test_add_func ("/gnome/rdp/monitor", test_monitor);
  return g_test_run ();
}
