/* One process per authenticated NLA connection. The account and PAM
 * service are fixed by the administrator, never chosen by a network peer. */
#define _GNU_SOURCE
#include <errno.h>
#include <pwd.h>
#include <security/pam_appl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/resource.h>
#include <systemd/sd-bus.h>
#include <systemd/sd-login.h>
#include <unistd.h>

#define ACCOUNT "lu5je0"

static int
conversation (int count, const struct pam_message **msg,
              struct pam_response **result, void *data)
{
  const char **secret = data;
  struct pam_response *answers = calloc (count, sizeof *answers);

  if (!answers)
    return PAM_BUF_ERR;

  for (int i = 0; i < count; i++)
    {
      if (msg[i]->msg_style == PAM_TEXT_INFO || msg[i]->msg_style == PAM_ERROR_MSG)
        continue;
      if (msg[i]->msg_style != PAM_PROMPT_ECHO_OFF || !*secret ||
          !(answers[i].resp = strdup (*secret)))
        {
          for (int j = 0; j < i; j++)
            if (answers[j].resp)
              {
                explicit_bzero (answers[j].resp, strlen (answers[j].resp));
                free (answers[j].resp);
              }
          free (answers);
          return PAM_CONV_ERR;
        }
      *secret = NULL;
    }
  *result = answers;
  return PAM_SUCCESS;
}

static pam_handle_t *
authenticate (const char *password, const struct pam_conv *conv)
{
  pam_handle_t *pam = NULL;
  const void *user = NULL;
  int rc;

  if (!password || !*password || strlen (password) >= PAM_MAX_RESP_SIZE)
    return NULL;
  rc = pam_start ("gnome-rdp", ACCOUNT, conv, &pam);
  if (rc != PAM_SUCCESS)
    return NULL;
  rc = pam_authenticate (pam, PAM_DISALLOW_NULL_AUTHTOK);
  if (rc == PAM_SUCCESS)
    rc = pam_acct_mgmt (pam, 0);
  if (rc == PAM_SUCCESS && pam_get_item (pam, PAM_USER, &user) == PAM_SUCCESS &&
      user && strcmp (user, ACCOUNT) == 0)
    return pam;

  pam_end (pam, rc);
  return NULL;
}

#ifdef ENROLL
/* Use the same WinPR SAM serialization as the packaged GRD server. */
#include "grd-rdp-sam.c"
#include <winpr/ssl.h>

int
main (void)
{
  setrlimit (RLIMIT_CORE, &(struct rlimit) {0, 0});
  struct stat output;
  if (geteuid () != 0 || !isatty (STDIN_FILENO) ||
      fstat (STDOUT_FILENO, &output) || !S_ISFIFO (output.st_mode))
    return 1;
  char *password = getpass ("Linux password for " ACCOUNT ": ");
  const char *answer = password;
  const struct pam_conv conv = {conversation, &answer};
  pam_handle_t *pam = authenticate (password, &conv);
  g_autofree char *entry = NULL;

  if (pam && !answer && winpr_InitializeSSL (WINPR_SSL_INIT_DEFAULT))
    entry = create_sam_string (ACCOUNT, password);
  if (password)
    explicit_bzero (password, strlen (password));
  if (pam)
    pam_end (pam, PAM_SUCCESS);
  if (!entry || strstr (entry, ":::00000000000000000000000000000000:::"))
    {
      fputs ("PAM authentication or NLA setup failed. Enrollment unchanged.\n", stderr);
      return 1;
    }
  ssize_t size = strlen (entry);
  ssize_t written = write (STDOUT_FILENO, entry, size);
  explicit_bzero (entry, size);
  return written != size;
}
#else
static int
trusted_caller (int fd)
{
  struct ucred peer;
  socklen_t length = sizeof peer;
  char *unit = NULL;
  struct passwd *service = getpwnam ("gnome-remote-desktop");
  if (!service || getsockopt (fd, SOL_SOCKET, SO_PEERCRED, &peer, &length) ||
      peer.uid != service->pw_uid || sd_pid_get_unit (peer.pid, &unit) < 0)
    return 0;
  int trusted = strcmp (unit, "gnome-remote-desktop.service") == 0;
  free (unit);
  return trusted;
}

/* Only the active Wayland session belonging to the verified account is
 * eligible. login1 owns the lock, the RDP daemon gets no polkit grant. */
static int
eligible_session (const char *id, uid_t uid)
{
  char *type = NULL, *klass = NULL, *seat = NULL;
  uid_t owner;
  int eligible = id[0] && sd_session_get_uid (id, &owner) >= 0 && owner == uid &&
    sd_session_is_active (id) > 0 &&
    sd_session_get_class (id, &klass) >= 0 && !strcmp (klass, "user") &&
    sd_session_get_type (id, &type) >= 0 && !strcmp (type, "wayland") &&
    (sd_session_is_remote (id) > 0 ||
     (sd_session_get_seat (id, &seat) >= 0 && !strcmp (seat, "seat0")));
  free (seat);
  free (klass);
  free (type);
  return eligible;
}

/* Unlock returns once login1 has sent the signal. GNOME drops its
 * screencast inhibitor before it clears LockedHint. */
static int
ensure_unlocked (sd_bus *bus, const char *session)
{
  const char *name = "org.freedesktop.login1";
  const char *manager = "/org/freedesktop/login1";
  const char *interface = "org.freedesktop.login1.Manager";
  const char *path;
  sd_bus_message *reply = NULL;
  int ok = 0;

  if (sd_bus_call_method (bus, name, manager, interface, "GetSession",
                          NULL, &reply, "s", session) < 0 ||
      sd_bus_message_read (reply, "o", &path) <= 0)
    goto out;

  for (int i = 0; i < 60; i++)
    {
      int locked;
      if (sd_bus_get_property_trivial (bus, name, path, "org.freedesktop.login1.Session",
                                       "LockedHint", NULL, 'b', &locked) < 0)
        break;
      if (!locked)
        {
          ok = 1;
          break;
        }
      if (i == 0 &&
          sd_bus_call_method (bus, name, manager, interface, "UnlockSession",
                              NULL, NULL, "s", session) < 0)
        break;
      usleep (50000);
    }
out:
  sd_bus_message_unref (reply);
  return ok;
}

static int
complete_login (int fd, pam_handle_t *pam, uid_t uid)
{
  char session[64] = {0}, ready;
  uint8_t len;
  sd_bus *bus = NULL;
  char runtime[80];

  /* The system daemon binds this transaction to one session. The last
   * byte comes from GRD in that session only after the redirected client
   * authenticates. EOF or timeout cancels the transaction. */
  if (read (fd, &len, 1) != 1 || !len || len >= sizeof session ||
      recv (fd, session, len, MSG_WAITALL) != len || memchr (session, 0, len) ||
      read (fd, &ready, 1) != 1 || ready != 'R' ||
      !eligible_session (session, uid) || sd_bus_open_system (&bus) < 0)
    return 1;

  int unlocked = ensure_unlocked (bus, session);
  sd_bus_unref (bus);
  if (!unlocked || !eligible_session (session, uid) ||
      send (fd, "Y", 1, MSG_NOSIGNAL) != 1)
    return 1;

  /* GDM owns the actual login session. This PAM stack only asks the
   * running keyring to unlock once the user's runtime directory exists. */
  snprintf (runtime, sizeof runtime, "XDG_RUNTIME_DIR=/run/user/%u", uid);
  if (pam_putenv (pam, runtime) == PAM_SUCCESS &&
      pam_open_session (pam, PAM_SILENT) == PAM_SUCCESS)
    pam_close_session (pam, PAM_SILENT);
  return 0;
}

int
main (void)
{
  int fd = STDIN_FILENO;
  uint16_t length;
  char password[PAM_MAX_RESP_SIZE] = {0};
  const char *answer = password;
  const struct pam_conv conv = {conversation, &answer};
  struct passwd *user;
  uid_t uid;
  int result = 1;

  alarm (45);
  if (!trusted_caller (fd) || !(user = getpwnam (ACCOUNT)) || user->pw_uid == 0)
    return 1;
  uid = user->pw_uid;
  if (recv (fd, &length, sizeof length, MSG_WAITALL) != sizeof length ||
      !length || length >= sizeof password ||
      recv (fd, password, length, MSG_WAITALL) != length ||
      memchr (password, 0, length))
    return 1;

  pam_handle_t *pam = authenticate (password, &conv);
  explicit_bzero (password, sizeof password);
  if (!pam)
    return 1;
  if (!answer && send (fd, "Y", 1, MSG_NOSIGNAL) == 1)
    result = complete_login (fd, pam, uid);
  pam_end (pam, result == 0 ? PAM_SUCCESS : PAM_ABORT);
  return result;
}
#endif
