#pragma once

#include <chrono>
#include <cstdint>
#include <mutex>
#include <string>

namespace tui {
using Instant = std::chrono::steady_clock::time_point;

// Only counters and elapsed times cross thread boundaries. No request payloads.
struct Timing {
  uint64_t count = 0, total_ns = 0, max_ns = 0;
  void record(Instant start);
  double mean_us() const { return count ? total_ns / 1000.0 / count : 0; }
};

struct Metrics {
  Timing git, highlight, desktop;
  uint64_t requested = 0, scans = 0, merged = 0, cancelled = 0;
  uint64_t repo_hits = 0, repo_lookups = 0, repos = 0;
  uint64_t names_hits = 0, names_requests = 0;
};

class Stats {
 public:
  template <typename F>
  void update(F apply) {
    std::lock_guard lock(mutex_);
    apply(data_);
  }
  std::string report(bool json, size_t shells, size_t editors, size_t names);
 private:
  const Instant started_ = std::chrono::steady_clock::now();
  std::mutex mutex_;
  Metrics data_;
};

int show_stats(bool json);
}  // namespace tui
