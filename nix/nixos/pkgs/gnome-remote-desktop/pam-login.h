#pragma once

#include <gio/gio.h>
#include <glib/gstdio.h>
#include <gio/gunixsocketaddress.h>
#include <sys/socket.h>
#include <poll.h>
#include <errno.h>
#include <unistd.h>

#define PAM_ACCOUNT "lu5je0"
#define PAM_CHANNEL "grd-pam-channel"

static inline const char *
pam_sam_path (void)
{
  static gsize initialized;
  static char *sam;

  if (g_once_init_enter (&initialized))
    {
      const char *dir = g_getenv ("CREDENTIALS_DIRECTORY");
      if (dir)
        {
          sam = g_build_filename (dir, "gnome-rdp.sam", NULL);
          if (access (sam, F_OK) != 0 && errno == ENOENT)
            g_clear_pointer (&sam, g_free);
        }
      g_once_init_leave (&initialized, 1);
    }
  return sam;
}

static inline gboolean
pam_account_matches (const char *name)
{
  if (!name || !*name)
    return FALSE;

  /* The SAM and PAM stack both contain only the local account. Some
   * clients retain a Windows domain prefix in the delegated username. */
  const char *separator = strchr (name, '\\');
  if (separator)
    name = separator + 1;
  return g_ascii_strcasecmp (name, PAM_ACCOUNT) == 0;
}

static inline gboolean
pam_reply (int fd)
{
  char reply;
  struct pollfd item = { .fd = fd, .events = POLLIN };
  return poll (&item, 1, 12000) > 0 && recv (fd, &reply, 1, 0) == 1 && reply == 'Y';
}

static inline GSocket *
pam_login (const char *name, const char *password)
{
  g_autoptr (GSocketAddress) address = g_unix_socket_address_new ("/run/gnome-rdp-pam.sock");
  g_autoptr (GSocket) socket = NULL;
  g_autoptr (GCredentials) peer = NULL;
  g_autoptr (GError) error = NULL;
  uint16_t length;
  int fd;

  if (!password || !*password)
    {
      g_warning ("[RDP] CredSSP did not delegate a password");
      return NULL;
    }
  if (!pam_account_matches (name))
    {
      g_warning ("[RDP] Delegated account missing or different from the enrolled account");
      return NULL;
    }
  if (strlen (password) >= 512)
    {
      g_warning ("[RDP] Delegated credential exceeds PAM limits");
      return NULL;
    }

  socket = g_socket_new (G_SOCKET_FAMILY_UNIX, G_SOCKET_TYPE_STREAM,
                         G_SOCKET_PROTOCOL_DEFAULT, &error);
  if (!socket || !g_socket_connect (socket, address, NULL, &error))
    {
      g_warning ("[RDP] Cannot connect to PAM socket: %s", error->message);
      return NULL;
    }
  peer = g_socket_get_credentials (socket, NULL);
  if (!peer || g_credentials_get_unix_user (peer, NULL) != 0)
    {
      g_warning ("[RDP] Cannot verify PAM socket owner");
      return NULL;
    }
  fd = g_socket_get_fd (socket);
  length = strlen (password);
  if (send (fd, &length, sizeof length, MSG_NOSIGNAL) != sizeof length ||
      send (fd, password, length, MSG_NOSIGNAL) != length)
    {
      g_warning ("[RDP] Cannot send PAM request");
      return NULL;
    }
  if (!pam_reply (fd))
    {
      g_warning ("[RDP] PAM service rejected the request or timed out");
      return NULL;
    }
  return g_steal_pointer (&socket);
}
