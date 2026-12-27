#include "stats.h"
#include "local.h"

#include <sys/socket.h>
#include <sys/un.h>
#ifdef __APPLE__
#include <libproc.h>
#endif
#include <unistd.h>

#include <algorithm>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iomanip>
#include <sstream>

namespace tui {
using Clock = std::chrono::steady_clock;

void Timing::record(Instant start) {
  uint64_t ns = std::chrono::duration_cast<std::chrono::nanoseconds>(Clock::now() - start).count();
  ++count;
  total_ns += ns;
  max_ns = std::max(max_ns, ns);
}

std::string Stats::report(bool json, size_t shells, size_t editors, size_t names) {
  Metrics m;
  update([&](const Metrics& data) { m = data; });
  const auto uptime = std::chrono::duration_cast<std::chrono::seconds>(Clock::now() - started_).count();
  // Read process metadata only when requested. No periodic sampling or background timer.
  size_t rss = 0, threads = 0;
#ifdef __APPLE__
  proc_taskinfo info{};
  if (proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &info, sizeof(info)) == sizeof(info)) {
    rss = info.pti_resident_size / 1024;
    threads = info.pti_threadnum;
  }
#else
  std::ifstream status("/proc/self/status");
  std::string row;
  while (std::getline(status, row)) {
    if (row.compare(0, 6, "VmRSS:") == 0) std::istringstream(row.substr(6)) >> rss;
    if (row.compare(0, 8, "Threads:") == 0) std::istringstream(row.substr(8)) >> threads;
  }
#endif
  std::ostringstream out;
  out << std::fixed << std::setprecision(2);
  auto percent = [](uint64_t hits, uint64_t total) { return total ? hits * 100.0 / total : 0; };
  if (json) {
    auto timing = [&](const Timing& t) {
      out << "\"completed\":" << t.count << ",\"mean_us\":" << t.mean_us()
          << ",\"max_us\":" << t.max_ns / 1000.0;
    };
    out << "{\"pid\":" << getpid() << ",\"uptime_s\":" << uptime << ",\"rss_kib\":" << rss
        << ",\"threads\":" << threads << ",\"clients\":{\"zsh\":" << shells
        << ",\"json\":" << editors << "},\"metadata\":{\"entries\":" << names
        << ",\"requests\":" << m.names_requests << ",\"hits\":" << m.names_hits
        << "},\"repositories\":{\"entries\":" << m.repos << ",\"lookups\":" << m.repo_lookups
        << ",\"hits\":" << m.repo_hits << "},\"git\":{\"requests\":" << m.requested
        << ",\"scans\":" << m.scans << ",\"merged\":" << m.merged
        << ",\"cancelled\":" << m.cancelled << ',';
    timing(m.git);
    out << "},\"highlight\":{";
    timing(m.highlight);
    out << "},\"desktop\":{";
    timing(m.desktop);
    out << "}}\n";
  } else {
    out << "tui-bridge  pid " << getpid() << "  uptime " << uptime << "s  "
        << threads << " threads  RSS " << rss / 1024.0 << " MiB\n"
        << "Clients     " << shells << " Zsh  " << editors << " JSON (Neovim)\n"
        << "Git         " << m.requested << " requests  " << m.scans << " scans  "
        << m.merged << " merged  " << m.cancelled << " cancelled\n";
    auto cache = [&](const char* name, uint64_t size, uint64_t hits, uint64_t total) {
      out << name << size << " entries  " << hits << '/' << total << " hits  "
          << percent(hits, total) << "%\n";
    };
    cache("Metadata    ", names, m.names_hits, m.names_requests);
    cache("Git repos   ", m.repos, m.repo_hits, m.repo_lookups);
    out << "\nLatency (queue + work)    Completed       Mean (us)        Max (us)\n";
    auto timing = [&](const char* name, const Timing& t) {
      out << std::left << std::setw(23) << name << std::right << std::setw(12) << t.count
          << std::setw(16) << t.mean_us() << std::setw(16) << t.max_ns / 1000.0 << '\n';
    };
    timing("Git", m.git);
    timing("Highlight", m.highlight);
    timing("Desktop", m.desktop);
  }
  return out.str();
}

int show_stats(bool json) {
  sockaddr_un addr{};
  if (!socket_address(addr)) return 1;
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd < 0) {
    std::perror("tui-bridge stats");
    return 1;
  }
  timeval timeout{2, 0};
  setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
  setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
  const std::string request = json ? "S\x1f\x1e" : "S\x1ftext\x1e";
  if (connect(fd, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) ||
      send(fd, request.data(), request.size(), MSG_NOSIGNAL) != static_cast<ssize_t>(request.size())) {
    std::perror("tui-bridge stats");
    close(fd);
    return 1;
  }
  std::string reply;
  char buf[2048];
  for (;;) {
    ssize_t n = recv(fd, buf, sizeof(buf), 0);
    if (n < 0 && errno == EINTR) continue;
    if (n <= 0 || reply.size() >= 16384) {
      close(fd);
      std::fprintf(stderr, "No stats reply. Check the running tui-bridge service version.\n");
      return 1;
    }
    reply.append(buf, n);
    if (reply.back() == '\x1e') break;
  }
  close(fd);
  reply.pop_back();
  std::fwrite(reply.data(), 1, reply.size(), stdout);
  return 0;
}
}  // namespace tui
