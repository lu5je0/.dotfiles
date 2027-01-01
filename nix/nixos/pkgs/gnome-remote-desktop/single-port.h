#pragma once

#include <gio/gio.h>
#include <gio/gunixsocketaddress.h>
#include <pwd.h>
#include <string.h>
#include <unistd.h>
#include <systemd/sd-login.h>

/* Only an active local desktop can take over an initial RDP connection.
 * A remote GDM session, SSH or a text console must stay on the login path. */
static inline char *
local_desktop_id (uid_t uid)
{
  g_autofree char *id = NULL;
  g_autofree char *type = NULL;
  g_autofree char *klass = NULL;
  uid_t active;

  gboolean eligible = sd_seat_get_active ("seat0", &id, &active) >= 0 && active == uid &&
         sd_session_is_remote (id) == 0 &&
         sd_session_get_class (id, &klass) >= 0 && g_str_equal (klass, "user") &&
         sd_session_get_type (id, &type) >= 0 && g_str_equal (type, "wayland");
  return eligible ? g_steal_pointer (&id) : NULL;
}

static inline gboolean
local_desktop_active (uid_t uid)
{
  g_autofree char *id = local_desktop_id (uid);
  return id != NULL;
}

static inline GSocketAddress *
desktop_address (uid_t uid)
{
  g_autofree char *name = g_strdup_printf ("gnome-rdp-share-%u", uid);

  return g_unix_socket_address_new_with_type (name, -1,
                                             G_UNIX_SOCKET_ADDRESS_ABSTRACT);
}

static inline gboolean
peer_is (GSocket *socket, uid_t uid)
{
  g_autoptr (GCredentials) peer = g_socket_get_credentials (socket, NULL);

  return peer && g_credentials_get_unix_user (peer, NULL) == uid;
}

/* Pass the original TCP socket, preserving the source IP and all RDP bytes.
 * Abstract sockets have no filesystem permissions: verify both endpoints. */
static inline gboolean
send_to_desktop (GSocketConnection *client, uid_t uid)
{
  g_autoptr (GSocketAddress) address = desktop_address (uid);
  g_autoptr (GSocket) socket = NULL;
  g_autoptr (GSocketConnection) channel = NULL;
  int fd = g_socket_get_fd (g_socket_connection_get_socket (client));

  socket = g_socket_new (G_SOCKET_FAMILY_UNIX, G_SOCKET_TYPE_STREAM,
                         G_SOCKET_PROTOCOL_DEFAULT, NULL);
  if (!socket)
    return FALSE;

  g_socket_set_blocking (socket, FALSE);
  if (!g_socket_connect (socket, address, NULL, NULL) || !peer_is (socket, uid))
    return FALSE;

  channel = g_socket_connection_factory_create_connection (socket);
  return g_unix_connection_send_fd (G_UNIX_CONNECTION (channel), fd, NULL, NULL);
}

static inline GSocketConnection *
receive_client (GSocketConnection *channel, uid_t uid)
{
  GSocket *socket = g_socket_connection_get_socket (channel);
  g_autoptr (GSocket) client = NULL;
  int fd;

  if (!peer_is (socket, uid))
    return NULL;

  g_socket_set_timeout (socket, 1);
  fd = g_unix_connection_receive_fd (G_UNIX_CONNECTION (channel), NULL, NULL);
  if (fd < 0)
    return NULL;

  client = g_socket_new_from_fd (fd, NULL);
  if (!client)
    {
      close (fd);
      return NULL;
    }

  return g_socket_connection_factory_create_connection (client);
}

/* Virtual outputs created by Mutter have no DRM connector. DPMS blanking
 * alone does not count as unplugging a monitor. */
static inline gboolean
has_physical_monitor (const char *drm)
{
  g_autoptr (GDir) dir = g_dir_open (drm, 0, NULL);
  const char *name;

  while (dir && (name = g_dir_read_name (dir)))
    {
      if (!g_str_has_prefix (name, "card") || !strchr (name, '-') ||
          strstr (name, "-Writeback-"))
        continue;

      g_autofree char *enabled = g_build_filename (drm, name, "enabled", NULL);
      g_autofree char *status = g_build_filename (drm, name, "status", NULL);
      g_autofree char *state = NULL;
      g_autofree char *connection = NULL;

      if (g_file_get_contents (enabled, &state, NULL, NULL) &&
          g_str_equal (g_strchomp (state), "enabled") &&
          g_file_get_contents (status, &connection, NULL, NULL) &&
          g_str_equal (g_strchomp (connection), "connected"))
        return TRUE;
    }

  return FALSE;
}
