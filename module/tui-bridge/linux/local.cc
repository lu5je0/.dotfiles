// User-owned listener for launchd and unmanaged Unix installations.
// Linux systemd activation still passes an already listening socket on fd 3.
#include "local.h"

#include <fcntl.h>
#include <spawn.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <string>

extern char** environ;

namespace tui {
bool socket_address(sockaddr_un& addr) {
  const char* base = nullptr;
#ifndef __APPLE__
  base = std::getenv("XDG_RUNTIME_DIR");
#endif
  const char* suffix = "/tui-bridge/socket";
  if (!base || base[0] != '/') {
    base = std::getenv("HOME");
    suffix = "/.local/state/tui-bridge/socket";
  }
  if (!base || base[0] != '/') return false;
  addr.sun_family = AF_UNIX;
#ifdef __APPLE__
  addr.sun_len = sizeof(addr);
#endif
  int n = std::snprintf(addr.sun_path, sizeof(addr.sun_path), "%s%s", base, suffix);
  return n > 0 && n < static_cast<int>(sizeof(addr.sun_path));
}

int local_listener() {
  sockaddr_un addr{};
  if (!socket_address(addr)) return -1;
  auto dir = std::filesystem::path(addr.sun_path).parent_path();
  std::error_code ec;
  std::filesystem::create_directories(dir, ec);
  struct stat st{};
  if (ec || lstat(dir.c_str(), &st) || !S_ISDIR(st.st_mode) ||
      st.st_uid != geteuid() || (st.st_mode & 0077)) return -1;

  // Hold this lock for the lifetime of the process. Only its owner may
  // replace a stale socket. Never remove a live systemd listener or a file.
  int lock = open((dir / "lock").c_str(), O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0600);
  if (lock < 0 || flock(lock, LOCK_EX | LOCK_NB)) return -1;
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd < 0) return -1;
  if (!lstat(addr.sun_path, &st)) {
    if (!S_ISSOCK(st.st_mode) || st.st_uid != geteuid() ||
        connect(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) == 0 ||
        errno != ECONNREFUSED || unlink(addr.sun_path)) return -1;
    close(fd);
    fd = socket(AF_UNIX, SOCK_STREAM, 0);
  }
  if (fd < 0 || bind(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) ||
      chmod(addr.sun_path, 0600) || listen(fd, 64)) return -1;
  return fd;
}

static bool ready(sockaddr_un& addr) {
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd < 0) return false;
  bool ok = connect(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) == 0;
  close(fd);
  return ok;
}

int ensure_server([[maybe_unused]] char* executable) {
  sockaddr_un addr{};
  if (!socket_address(addr)) return 1;
  if (ready(addr)) return 0;
#if defined(TUI_BRIDGE_MANAGED) && defined(__APPLE__)
  // kickstart without -k leaves an already running agent alone.
  char tool[] = "/bin/launchctl", verb[] = "kickstart";
  auto target = "gui/" + std::to_string(getuid()) + "/org.nixos.tui-bridge";
  char* args[] = {tool, verb, target.data(), nullptr};
  pid_t pid;
  if (posix_spawn(&pid, tool, nullptr, nullptr, args, environ)) return 1;
  while (waitpid(pid, nullptr, 0) < 0 && errno == EINTR) {}
#elif !defined(TUI_BRIDGE_MANAGED)
  // A short-lived starter may exit with its terminal. The server gets a
  // fresh session, no TTY and no inherited pipes from Zsh or Neovim.
  posix_spawnattr_t attr;
  posix_spawn_file_actions_t files;
  if (posix_spawnattr_init(&attr) || posix_spawn_file_actions_init(&files)) return 1;
  short flags = POSIX_SPAWN_SETSID;
#ifdef __APPLE__
  flags |= POSIX_SPAWN_CLOEXEC_DEFAULT;
#elif defined(__GLIBC__)
#if __GLIBC_PREREQ(2, 34)
  if (posix_spawn_file_actions_addclosefrom_np(&files, 3)) return 1;
#endif
#endif
  if (posix_spawnattr_setflags(&attr, flags)) return 1;
  for (int i = 0; i < 3; ++i)
    if (posix_spawn_file_actions_addopen(&files, i, "/dev/null", O_RDWR, 0)) return 1;
  pid_t pid;
  char mode[] = "--serve-local";
  char* args[] = {executable, mode, nullptr};
  if (posix_spawnp(&pid, executable, &files, &attr, args, environ)) return 1;
#else
  return 1;  // systemd owns the Linux socket.
#endif
  // Concurrent starters (or launchd at login) can win the race.
  for (int i = 0; i < 100; ++i) {
    usleep(5000);
    if (ready(addr)) return 0;
  }
  return 1;
}
}  // namespace tui
