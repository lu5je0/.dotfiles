// One per-user Unix socket for Zsh (RS frames) and Neovim (JSON lines).
#include "../bridge-server.h"
#include "stats.h"
#include "local.h"

#include <algorithm>
#include "../prompt/src/gitstatus.h"
#include "../prompt/src/highlight.h"

#include <errno.h>
#include <fcntl.h>
#ifdef __GLIBC__
#include <malloc.h>
#endif
#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#include <dispatch/dispatch.h>
#endif
#include <poll.h>
#include <pthread.h>
#include <atomic>
#include <signal.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstring>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <sstream>
#include <thread>
#include <vector>

namespace {
using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;
struct Names {
  std::unordered_set<std::string> commands;
  tui::ShellHints hints;

  void add(const std::string& field) {
    constexpr char hint = '\x1d';
    if (field.empty()) return;
    if (field[0] != hint) commands.insert(field);
    else if (field == "\x1dno-comments") hints.comments = false;
    else if (field == "\x1dno-autocd") hints.autocd = false;
    else if (auto pos = field.find(hint, 1); pos != std::string::npos)
      hints.aliases.emplace(field.substr(pos + 1), field.substr(1, pos - 1));
  }
};
using Task = std::function<void()>;
constexpr char US = 31, RS = 30;
// Allow JSON escaping around the 64 MiB clipboard limit. Bound wire data
// without preallocating the limit on small or idle connections.
constexpr size_t maxMessage = 128 << 20;
int listener = 3;  // systemd socket activation, Accept=no

// One lazy, serial queue per subsystem. Neither Git nor blocking clipboard I/O
// can hold up keystrokes. Threads and caches are shared across all clients.
class Worker {
 public:
  explicit Worker(const char* name, bool desktop = false) : name_(name), desktop_(desktop) {}

  bool submit(Task task, size_t bytes = 0) {
    std::lock_guard lock(mutex_);
    if (bytes && (jobs_.size() >= 512 || bytes_ + bytes > maxMessage)) return false;
    retiring_ = false;
    if (!started_) {
      std::thread(&Worker::run, this).detach();
      started_ = true;
    }
    jobs_.emplace_back(std::move(task), bytes);
    bytes_ += bytes;
    ready_.notify_one();
    return true;
  }

  // Drain in order without blocking the socket loop. If a new client submits
  // work during teardown, the same thread runs it after cleanup.
  void retire(Task cleanup = {}) {
    std::lock_guard lock(mutex_);
    if (!started_ || retiring_) return;
    if (cleanup) jobs_.emplace_back(std::move(cleanup), 0);
    retiring_ = true;
    ready_.notify_one();
  }

 private:
  void run() {
#ifdef __APPLE__
    pthread_setname_np(name_);
#else
    pthread_setname_np(pthread_self(), name_);
#endif
    for (;;) {
      Task task;
      {
        std::unique_lock lock(mutex_);
        ready_.wait(lock, [&] { return !jobs_.empty() || retiring_; });
        if (jobs_.empty()) {
          started_ = false;
          return;
        }
        task = std::move(jobs_.front().first);
        bytes_ -= jobs_.front().second;
        jobs_.pop_front();
      }
#ifdef __APPLE__
      // AppKit and Carbon TIS must run on the main run loop.
      if (desktop_) {
        dispatch_sync_f(dispatch_get_main_queue(), &task,
                        [](void* arg) { (*static_cast<Task*>(arg))(); });
        continue;
      }
#endif
      task();
    }
  }
  const char* name_;
  [[maybe_unused]] const bool desktop_;
  bool started_ = false, retiring_ = false;
  size_t bytes_ = 0;
  std::deque<std::pair<Task, size_t>> jobs_;
  std::mutex mutex_;
  std::condition_variable ready_;
};

struct Client {
  int fd;
  bool json = false, identified = false, monitor = false;
  std::string in, out, cwd, path;
  size_t sent = 0;
  std::shared_ptr<const Names> names;
  std::shared_ptr<std::atomic_bool> cancelled;
  explicit Client(int socket) : fd(socket) {}
};

// Only the event loop touches sockets. Route by a monotonic connection ID,
// never by descriptor: an old response can arrive after an fd is reused.
struct Reply {
  uint64_t id;
  std::string data;
};
std::mutex replyLock;
std::deque<Reply> replies;
int wakeup[2];

bool configure(int fd) {
  return fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 && fcntl(fd, F_SETFL, O_NONBLOCK) == 0;
}

void post(uint64_t id, std::string data) {
  {
    std::lock_guard lock(replyLock);
    replies.push_back({id, std::move(data)});
  }
  while (write(wakeup[1], "x", 1) == -1 && errno == EINTR) {}
}

// Exact-directory subscribers can join even a running scan. Other directories
// are resolved by libgit2 on the serial worker, never by the socket thread.
class GitRequests {
  struct Waiter {
    uint64_t id;
    std::string tag;
    Clock::time_point queued;
  };
  struct Batch {
    std::atomic_bool cancelled{false};
    std::vector<Waiter> waiters;
  };

 public:
  GitRequests(Worker& worker, tui::Stats& stats) : worker_(worker), stats_(stats) {}

  bool request(uint64_t id, std::string tag, std::string dir) {
    Waiter waiter{id, std::move(tag), Clock::now()};
    std::lock_guard lock(mutex_);
    if (pending_ >= 512) return false;
    auto& batch = batches_[dir];
    if (!batch) {
      batch = std::make_shared<Batch>();
      const auto size = dir.size() + 1;
      if (!worker_.submit([this, batch, dir, queued = waiter.queued] {
            auto result = gitstatus::Query(dir, queued, batch->cancelled);
            complete(dir, batch, std::move(result));
          }, size)) {
        batches_.erase(dir);
        return false;
      }
    }
    batch->waiters.push_back(std::move(waiter));
    ++pending_;
    stats_.update([](auto& m) { ++m.requested; });
    return true;
  }

  void disconnect(uint64_t id) {
    std::lock_guard lock(mutex_);
    const auto before = pending_;
    for (auto it = batches_.begin(); it != batches_.end();) {
      auto& batch = *it->second;
      auto& list = batch.waiters;
      auto end = std::remove_if(list.begin(), list.end(), [id](const auto& w) { return w.id == id; });
      pending_ -= list.end() - end;
      list.erase(end, list.end());
      if (list.empty()) {
        batch.cancelled = true;
        it = batches_.erase(it);
      } else {
        ++it;
      }
    }
    if (pending_ != before) stats_.update([&](auto& m) { m.cancelled += before - pending_; });
  }

 private:
  void complete(const std::string& dir, const std::shared_ptr<Batch>& batch,
                gitstatus::Result result) {
    std::vector<Waiter> waiters;
    {
      std::unique_lock lock(mutex_);
      // A late subscriber may have joined this directory after a sibling
      // directory's scan finished. It must see a fresh status in that case.
      if (!batch->cancelled && result.merged_until != Clock::time_point{} &&
          batch->waiters.back().queued >= result.merged_until) {
        lock.unlock();
        result = gitstatus::Query(dir, Clock::now(), batch->cancelled);
        lock.lock();
      }
      // A replacement request may already own this directory after cancellation.
      if (!batch->cancelled) {
        batches_.erase(dir);
        waiters.swap(batch->waiters);
        pending_ -= waiters.size();
      }
    }
    stats_.update([&](auto& m) {
      m.repos = gitstatus::CachedRepos();
      const bool merged = result.merged_until != Clock::time_point{};
      if (result.scanned || merged) {
        ++m.repo_lookups;
        m.repo_hits += result.cache_hit;
      }
      m.scans += result.scanned;
      if (!waiters.empty()) m.merged += waiters.size() - 1 + merged;
      for (const auto& w : waiters) m.git.record(w.queued);
    });
    for (auto& w : waiters) post(w.id, w.tag + result.fields + RS);
  }

  Worker& worker_;
  tui::Stats& stats_;
  std::mutex mutex_;
  std::map<std::string, std::shared_ptr<Batch>> batches_;
  size_t pending_ = 0;
};

struct Server {
  Worker git{"tui-git"}, editor{"tui-highlight"}, bridge{"tui-desktop", true};
  tui::Stats stats;
  GitRequests requests{git, stats};
  std::map<uint64_t, Client> clients;
  uint64_t next = 0;
  bool bridgeReady = false;
  size_t shells = 0;
  Clock::time_point retireAt = Clock::time_point::max();
  Clock::time_point nextSweep = Clock::time_point::max();

  // Zsh reconnects after every command. Reuse parsed name sets across short
  // disconnects. Compare the entire payload to isolate per-shell aliases.
  struct NameEntry {
    std::string key;
    std::shared_ptr<const Names> names;
  };
  std::deque<NameEntry> metadata;

  std::shared_ptr<const Names> namesFor(std::string line) {
    auto hit = std::find_if(metadata.begin(), metadata.end(),
                            [&](const auto& entry) { return entry.key == line; });
    stats.update([&](auto& m) {
      ++m.names_requests;
      m.names_hits += hit != metadata.end();
    });
    if (hit != metadata.end()) {
      std::rotate(metadata.begin(), hit, hit + 1);
      return metadata.front().names;
    }
    auto names = std::make_shared<Names>();
    std::istringstream fields(line);
    std::string word;
    while (std::getline(fields, word, US)) names->add(word);
    if (line.size() <= 65536) {
      if (metadata.size() == 4) metadata.pop_back();
      metadata.push_front({std::move(line), names});
    }
    return names;
  }

  bool frame(uint64_t id, Client& client, std::string line) {
    const size_t size = line.size() + 1;
    const auto queued = Clock::now();
    if (client.monitor) {
      if (!client.out.empty() || (line != "S\x1f" && line != "S\x1ftext")) return false;
      size_t editors = 0;
      for (const auto& [_, c] : clients) editors += c.json;
      client.out = stats.report(line.size() == 2, shells, editors, metadata.size()) + RS;
      return true;
    }
    if (client.json) {
      if (!bridgeReady) {
        bridge.submit(bridge_server_init);
        bridgeReady = true;
      }
      return bridge.submit([this, id, queued, line = std::move(line)] {
        bridge_client_request(id, line.c_str());
        stats.update([&](auto& m) { m.desktop.record(queued); });
      }, size);
    }
    auto sep = line.find(US);
    if (!sep || sep == std::string::npos) return false;
    std::string tag = line.substr(0, sep);
    line.erase(0, sep + 1);
    if (tag == "C") {
      sep = line.find(US);
      if (sep == std::string::npos) return false;
      client.cwd = line.substr(0, sep);
      client.path = line.substr(sep + 1);
      return true;
    }
    if (tag == "N") {
      client.names = namesFor(std::move(line));
      return true;
    }
    if (tag.size() < 2 || tag.size() > 21 ||
        tag.find_first_not_of("0123456789", 1) != std::string::npos) return false;
    if (tag[0] == 'G') {
      if (nextSweep == Clock::time_point::max()) nextSweep = Clock::now() + 10s;
      return requests.request(id, std::move(tag), std::move(line));
    }
    if (tag[0] != 'H' || size > 8192) return false;
    return editor.submit([this, id, queued, tag, line = std::move(line), names = client.names,
                          cwd = client.cwd, path = client.path, cancelled = client.cancelled] {
      if (*cancelled) return;
      static const Names empty;
      const auto& shell = names ? *names : empty;
      auto result = tui::highlight(line, cwd, path, shell.commands, shell.hints);
      stats.update([&](auto& m) { m.highlight.record(queued); });
      post(id, tag + US + result + RS);
    }, size + client.path.size() + client.cwd.size());
  }

  bool readClient(uint64_t id, Client& client) {
    char buf[16384];
    ssize_t n = recv(client.fd, buf, sizeof(buf), 0);
    if (n <= 0) return n < 0 && (errno == EAGAIN || errno == EINTR);
    if (!client.identified) {
      client.identified = true;
      client.json = buf[0] == '{';
      client.monitor = buf[0] == 'S';
      if (!client.json && !client.monitor) {
        client.cancelled = std::make_shared<std::atomic_bool>(false);
        ++shells;
        retireAt = Clock::time_point::max();
      }
    }
    auto& in = client.in;
    size_t start = in.size();
    in.append(buf, n);
    if (in.size() > (client.json ? maxMessage : 512 << 10)) return false;
    size_t end, pos = 0;
    while ((end = in.find(client.json ? '\n' : RS, start)) != std::string::npos) {
      if (pos == 0 && end + 1 == in.size()) {
        in.pop_back();
        std::string whole;
        whole.swap(in);
        return frame(id, client, std::move(whole));
      }
      if (!frame(id, client, in.substr(pos, end - pos))) return false;
      pos = start = end + 1;
    }
    in.erase(0, pos);
    if (in.empty() && in.capacity() > 8192) std::string().swap(in);
    return true;
  }

  void drop(uint64_t id) {
    auto it = clients.find(id);
    if (it == clients.end()) return;
    if (it->second.json)
      bridge.submit([id] { bridge_client_disconnect(id); });
    if (auto& cancelled = it->second.cancelled) {
      *cancelled = true;
      requests.disconnect(id);
      // Zsh also disconnects around external commands to avoid leaking its fd.
      // Keep warm caches across short commands, never the cancelled query.
      if (--shells == 0) retireAt = Clock::now() + 2s;
    }
    close(it->second.fd);
    clients.erase(it);
  }

  void flushReplies() {
    char signals[512];
    while (read(wakeup[0], signals, sizeof(signals)) > 0) {}
    std::deque<Reply> batch;
    {
      std::lock_guard lock(replyLock);
      batch.swap(replies);
    }
    for (auto& item : batch) {
      auto it = clients.find(item.id);
      if (it == clients.end()) continue;
      auto& out = it->second.out;
      if (out.size() + item.data.size() > maxMessage) drop(item.id);
      else if (out.empty()) out = std::move(item.data);
      else out += item.data;
    }
  }

  bool writeClient(Client& client) {
    auto& out = client.out;
    ssize_t n = send(client.fd, out.data() + client.sent, out.size() - client.sent, MSG_NOSIGNAL);
    if (n < 0) return errno == EAGAIN || errno == EINTR;
    client.sent += n;
    if (client.sent == out.size()) {
      client.sent = 0;
      std::string().swap(out);
    }
    return true;
  }

  void connectClient() {
#ifdef __APPLE__
    int fd = accept(listener, nullptr, nullptr);
    if (fd < 0) return;
    uid_t uid;
    gid_t gid;
    if (clients.size() >= 256 || !configure(fd) || getpeereid(fd, &uid, &gid) || uid != geteuid()) {
#else
    int fd = accept4(listener, nullptr, nullptr, SOCK_NONBLOCK | SOCK_CLOEXEC);
    if (fd < 0) return;
    ucred cred{};
    socklen_t len = sizeof(cred);
    if (clients.size() >= 256 || getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cred, &len) ||
        cred.uid != geteuid()) {
#endif
      close(fd);
      return;
    }
    clients.try_emplace(++next, fd);
  }

  void run() {
    std::vector<pollfd> pollset;
    std::vector<uint64_t> ids;
    for (;;) {
      auto now = Clock::now();
      if (now >= retireAt) {
        metadata.clear();
        editor.retire();
        git.retire([this] {
          gitstatus::Shutdown();
          stats.update([](auto& m) { m.repos = 0; });
#ifdef __GLIBC__
          malloc_trim(0);
#endif
        });
        nextSweep = retireAt = Clock::time_point::max();
      } else if (now >= nextSweep) {
        nextSweep = now + 10s;
        git.submit([this] {
          gitstatus::Expire();
          stats.update([](auto& m) { m.repos = gitstatus::CachedRepos(); });
#ifdef __GLIBC__
          malloc_trim(0);
#endif
        });
      }
      pollset = {{listener, POLLIN, 0}, {wakeup[0], POLLIN, 0}};
      ids.clear();
      for (auto& [id, c] : clients) {
        pollset.push_back({c.fd, short(POLLIN | (c.out.empty() ? 0 : POLLOUT)), 0});
        ids.push_back(id);
      }
      auto deadline = std::min(nextSweep, retireAt);
      int timeout = deadline == Clock::time_point::max() ? -1 :
                    std::chrono::ceil<std::chrono::milliseconds>(deadline - now).count();
      if (poll(pollset.data(), pollset.size(), timeout) < 0) {
        if (errno == EINTR) continue;
        std::_Exit(1);
      }
      if (pollset[0].revents & POLLIN) connectClient();
      for (size_t i = 0; i < ids.size(); ++i) {
        auto events = pollset[i + 2].revents;
        if (!events) continue;
        auto& c = clients.at(ids[i]);
        // Drain a final request (e.g. VimLeavePre) even when POLLHUP accompanies it.
        if ((events & (POLLIN | POLLHUP | POLLERR)) && !readClient(ids[i], c)) drop(ids[i]);
        else if ((events & POLLOUT) && !writeClient(c)) drop(ids[i]);
      }
      if (pollset[1].revents & POLLIN) flushReplies();
    }
  }
};
}  // namespace

extern "C" void bridge_server_send(uint64_t id, const char* line) {
  std::string data;
  data.reserve(std::strlen(line) + 1);
  data.append(line).push_back('\n');
  post(id, std::move(data));
}

int main(int argc, char** argv) {
  if (argc >= 2 && std::strcmp(argv[1], "stats") == 0) {
    if (argc == 2) return tui::show_stats(false);
    if (argc == 3 && std::strcmp(argv[2], "--json") == 0) return tui::show_stats(true);
    std::fprintf(stderr, "Usage: tui-bridge stats [--json]\n");
    return 2;
  }
  if (argc == 2 && std::strcmp(argv[1], "--ensure") == 0)
    return tui::ensure_server(argv[0]);
  if (argc == 2 && std::strcmp(argv[1], "--serve-local") == 0) {
    umask(0077);
    listener = tui::local_listener();
    if (listener < 0) return 1;
    if (chdir("/") != 0) return 1;
#ifdef __linux__
  } else if (argc == 2 && std::strcmp(argv[1], "--serve") == 0) {
    int listening = 0;
    socklen_t len = sizeof(listening);
    if (getsockopt(listener, SOL_SOCKET, SO_ACCEPTCONN, &listening, &len) || !listening) {
      std::fprintf(stderr, "Start tui-bridge.socket with systemd --user (expected fd 3).\n");
      return 1;
    }
#endif
  } else {
    return bridge_cli_main(argc, argv);
  }
  signal(SIGPIPE, SIG_IGN);
  signal(SIGCHLD, SIG_IGN);
  if (!configure(listener) || pipe(wakeup) || !configure(wakeup[0]) || !configure(wakeup[1]))
    return 1;
#ifdef __GLIBC__
  mallopt(M_ARENA_MAX, 2);
#endif
  Server server;
#ifdef __APPLE__
  // Keep the main run loop alive even before the first IME subscription.
  CFRunLoopSourceContext context{};
  context.perform = [](void*) {};
  auto source = CFRunLoopSourceCreate(nullptr, 0, &context);
  CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopDefaultMode);
  CFRelease(source);
  std::thread([&] { server.run(); }).detach();
  CFRunLoopRun();
  std::_Exit(1);
#else
  server.run();
#endif
}
