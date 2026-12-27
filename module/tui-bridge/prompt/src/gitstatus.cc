// Copyright 2019 Roman Perepelitsa.
//
// This file is part of GitStatus.
// Modified for tui-bridge (2026-12-27): dispatch Git and highlight requests separately.
//
// GitStatus is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// GitStatus is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with GitStatus. If not, see <https://www.gnu.org/licenses/>.

#include <sched.h>
#include <thread>
#include <time.h>

#include <algorithm>
#include <cstddef>
#include <future>
#include <string>

#include <git2.h>

#include "check.h"
#include "git.h"
#include "logging.h"
#include "options.h"
#include "print.h"
#include "repo.h"
#include "repo_cache.h"
#include "gitstatus.h"
#include "response.h"
#include "scope_guard.h"
#include "thread_pool.h"
#include "timer.h"

namespace gitstatus {
namespace {

using namespace std::string_literals;

size_t ScanThreads() {
#ifdef __APPLE__
  return std::clamp(std::thread::hardware_concurrency(), 2u, 4u);
#else
  cpu_set_t cpus;
  if (sched_getaffinity(0, sizeof(cpus), &cpus) != 0) return 2;
  // Keep two workers for nested tag jobs, cap the shared pool on large hosts.
  return std::clamp(CPU_COUNT(&cpus), 2, 4);
#endif
}

void Truncate(std::string& s, size_t max_len) {
  if (s.size() > max_len) s.resize(max_len);
}

void ProcessRequest(const Limits& opts, Repo* repo, const std::atomic_bool& cancelled,
                    std::string& output) {
  Timer timer;
  ON_SCOPE_EXIT(&) { timer.Report("request"); };

  // Request IDs are connection-local. Attach them only when sending a reply.
  ResponseWriter resp("", output);

  git_config* cfg;
  VERIFY(!git_repository_config(&cfg, repo->repo())) << GitError();
  ON_SCOPE_EXIT(=) { git_config_free(cfg); };
  VERIFY(!git_config_refresh(cfg)) << GitError();

  // Symbolic reference if and only if the repo is empty.
  git_reference* head = Head(repo->repo());
  if (!head) return;
  ON_SCOPE_EXIT(=) { git_reference_free(head); };

  // Null if and only if the repo is empty.
  const git_oid* head_target = git_reference_target(head);

  // Looking up tags may take some time. Do it in the background while we check for stuff.
  // Note that GetTagName() doesn't access index, so it'll overlap with index reading and
  // parsing.
  std::future<std::string> tag = repo->GetTagName(head_target);
  ON_SCOPE_EXIT(&) {
    if (tag.valid()) {
      try {
        tag.wait();
      } catch (const Exception&) {
      }
    }
  };

  // Repository working directory. Absolute; no trailing slash. E.g., "/home/romka/gitstatus".
  StringView workdir(git_repository_workdir(repo->repo()));
  if (workdir.len == 0) return;
  if (workdir.len > 1 && workdir.ptr[workdir.len - 1] == '/') --workdir.len;
  resp.Print(workdir);

  // Revision. Either 40 hex digits or an empty string for empty repo.
  resp.Print(head_target ? git_oid_tostr_s(head_target) : "");

  // Local branch name (e.g., "master") or empty string if not on a branch.
  resp.Print(LocalBranchName(head));

  // Remote tracking branch or null.
  RemotePtr remote = GetRemote(repo->repo(), head);

  // Tracking remote branch name (e.g., "master") or empty string if there is no tracking remote.
  resp.Print(remote ? remote->branch : "");

  // Tracking remote name (e.g., "origin") or empty string if there is no tracking remote.
  resp.Print(remote ? remote->name : "");

  // Tracking remote URL or empty string if there is no tracking remote.
  resp.Print(remote ? remote->url : "");

  // Repository state, A.K.A. action. For example, "merge".
  resp.Print(RepoState(repo->repo()));

  // Look for staged, unstaged and untracked. This is where most of the time is spent.
  if (cancelled) return;
  auto stats = repo->GetIndexStats(head_target, cfg, cancelled);
  if (cancelled) return;

  // The number of files in the index.
  resp.Print(stats.index_size);
  // The number of staged changes. At most opts.max_num_staged.
  resp.Print(stats.num_staged);
  // The number of unstaged changes. At most opts.max_num_unstaged. 0 if index is too large.
  resp.Print(stats.num_unstaged);
  // The number of conflicted changes. At most opts.max_num_conflicted. 0 if index is too large.
  resp.Print(stats.num_conflicted);
  // The number of untracked changes. At most opts.max_num_untracked. 0 if index is too large.
  resp.Print(stats.num_untracked);

  // Upstream and push often point at HEAD or the same commit. Keep this
  // shortcut local to the request. Symbolic refs still use normal resolution.
  const git_oid* counted = nullptr;
  size_t ahead = 0, behind = 0;
  auto printDivergence = [&](git_reference* ref) {
    const auto* target = ref ? git_reference_target(ref) : nullptr;
    if (!ref || (target && head_target && git_oid_equal(target, head_target))) {
      resp.Print("0");
      resp.Print("0");
      return;
    }
    if (!counted || !target || !git_oid_equal(counted, target)) {
      const char* name = git_reference_name(ref);
      ahead = CountRange(repo->repo(), name + "..HEAD"s);
      behind = CountRange(repo->repo(), "HEAD.."s + name);
      counted = target;
    }
    resp.Print(ahead);
    resp.Print(behind);
  };
  printDivergence(remote ? remote->ref : nullptr);

  // Number of stashes. Non-negative integer.
  resp.Print(NumStashes(repo->repo()));

  // Tag that points to HEAD (e.g., "v4.2") or empty string if there aren't any. The same as
  // `git describe --tags --exact-match`.
  resp.Print(tag.get());

  // The number of unstaged deleted files. At most stats.num_unstaged.
  resp.Print(stats.num_unstaged_deleted);
  // The number of staged new files. At most stats.num_staged.
  resp.Print(stats.num_staged_new);
  // The number of staged deleted files. At most stats.num_staged.
  resp.Print(stats.num_staged_deleted);

  // Push remote or null.
  PushRemotePtr push_remote = GetPushRemote(repo->repo(), head);

  // Push remote name (e.g., "origin") or empty string if there is no push remote.
  resp.Print(push_remote ? push_remote->name : "");

  // Push remote URL or empty string if there is no push remote.
  resp.Print(push_remote ? push_remote->url : "");

  printDivergence(push_remote ? push_remote->ref : nullptr);

  // The number of files in the index with skip-worktree bit set.
  resp.Print(stats.num_skip_worktree);
  // The number of files in the index with assume-unchanged bit set.
  resp.Print(stats.num_assume_unchanged);

  CommitMessage msg = head_target ? GetCommitMessage(repo->repo(), *head_target) : CommitMessage();
  Truncate(msg.summary, opts.max_commit_summary_length);
  resp.Print(msg.encoding);
  resp.Print(msg.summary);

  resp.Dump("with git status");
}

Limits limits;
std::unique_ptr<RepoCache> cache;

}  // namespace

// Called only by the serial Git worker. Index scans use a small shared pool.
size_t CachedRepos() {
  return cache ? cache->Size() : 0;
}

Result Query(const std::string& dir, Time queued, const std::atomic_bool& cancelled) {
  if (cancelled) return {};
  if (!cache) {
    g_min_log_level = FATAL;
    InitGlobalThreadPool(ScanThreads());
    git_libgit2_opts(GIT_OPT_ENABLE_STRICT_HASH_VERIFICATION, 0);
    git_libgit2_opts(GIT_OPT_DISABLE_INDEX_CHECKSUM_VERIFICATION, 1);
    git_libgit2_opts(GIT_OPT_DISABLE_INDEX_FILEPATH_VALIDATION, 1);
    git_libgit2_opts(GIT_OPT_DISABLE_READNG_PACKED_TAGS, 1);
    git_libgit2_init();
    limits.max_num_staged = limits.max_num_unstaged = -1;
    limits.max_num_conflicted = limits.max_num_untracked = -1;
    cache = std::make_unique<RepoCache>(limits);
  }
  Result result;
  try {
    // libgit2 discovers the real worktree, including nested repos and linked
    // worktrees. Do not guess ownership by comparing path prefixes.
    Repo* repo = cache->Open(dir, false, result.cache_hit);
    if (!repo || cancelled) return result;
    auto& snapshot = repo->snapshot;
    if (queued < snapshot.completed) {
      result.merged_until = snapshot.completed;
      result.fields = snapshot.fields;
    } else {
      result.scanned = true;
      ProcessRequest(limits, repo, cancelled, result.fields);
      if (!cancelled && result.fields.size() > 1 && result.fields[1] == '1') {
        snapshot = {Clock::now(), result.fields};
      }
    }
  } catch (const Exception&) {
    // ResponseWriter emits a no-repository reply during unwinding.
  }
  return result;
}

// Runs on the serial Git worker after requests have drained. Destroy Git
// objects while libgit2 and its workers are still available.
void Shutdown() {
  if (!cache) return;
  GlobalThreadPool()->Wait();
  cache.reset();
  ShutdownGlobalThreadPool();
  git_libgit2_shutdown();
}

void Expire() {
  if (cache) cache->Free(Clock::now() - std::chrono::seconds(30));
}

}  // namespace gitstatus
