#pragma once

#include <atomic>
#include <string>

#include "time.h"

namespace gitstatus {
struct Result {
  std::string fields = "\x1f" "0";  // Untagged no-repository response.
  bool cache_hit = false;
  bool scanned = false;
  Time merged_until{};
};
Result Query(const std::string& dir, Time queued, const std::atomic_bool& cancelled);
size_t CachedRepos();
void Expire();
void Shutdown();
}  // namespace gitstatus
