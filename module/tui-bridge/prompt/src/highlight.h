#pragma once

#include <string>
#include <unordered_map>
#include <unordered_set>

namespace tui {

// Zsh sends only classification hints. No alias bodies or variable values.
struct ShellHints {
  bool comments = true, autocd = true;
  std::unordered_map<std::string, std::string> aliases;
};

// ZLE regions with half-open character offsets, separated by ASCII US (0x1f).
// names contains shell-provided commands, functions and reserved words.
std::string highlight(const std::string& line, const std::string& cwd,
                      const std::string& path,
                      const std::unordered_set<std::string>& names,
                      const ShellHints& hints = {});

}  // namespace tui
