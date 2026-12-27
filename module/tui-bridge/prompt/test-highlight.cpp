#include "highlight.h"

#include <algorithm>
#include <cstdlib>
#include <iostream>

int main() {
  const std::unordered_set<std::string> names{
    "echo", "git", "grep", "sudo", "env", "ll", "函数", "noglob", "true"};
  int failures = 0;
  auto check = [&](const std::string& line, std::string expected) {
    // A printable separator keeps expected ZLE regions easy to inspect.
    std::replace(expected.begin(), expected.end(), '|', '\x1f');
    auto got = tui::highlight(line, "/", "/no-such-dir", names);
    if (got != expected) {
      std::cerr << line << "\nexpected " << expected << "\ngot " << got << "\n";
      ++failures;
    }
  };
  check("", "");
  check("   \t", "");
  check("ll -l --help", "0 2 fg=green|3 5 none|6 12 none");
  check("foo | grep abc && git",
        "0 3 fg=red,bold|4 5 none|6 10 fg=green|11 14 none|15 17 none|18 21 fg=green");
  check("sudo -u root git", "0 4 fg=green,underline|5 7 none|8 12 none|13 16 fg=green");
  check("env A=B git", "0 3 fg=green,underline|4 7 none|6 7 none|8 11 fg=green");
  check("A= B='a b' git", "0 2 none|3 10 none|5 10 none|5 10 fg=yellow|11 14 fg=green");
  check("函数 '你好🙂' | ll",
        "0 2 fg=green|3 8 none|3 8 fg=yellow|9 10 none|11 13 fg=green");
  check("echo \"你好 $USER\"", "0 4 fg=green|5 15 none|5 15 fg=yellow|9 14 fg=cyan");
  check("echo \"${HOME} x", "0 4 fg=green|5 15 none|5 15 fg=yellow|6 13 fg=cyan");
  check("echo a\\ b '*.c' *.cc",
        "0 4 fg=green|5 9 none|10 15 none|10 15 fg=yellow|16 20 none|16 17 fg=blue");
  check("noglob echo *.cc", "0 6 fg=green,underline|7 11 fg=green|12 16 none");
  check("echo tmp", "0 4 fg=green|5 8 underline");
  check("echo /tmp 2>&1", "0 4 fg=green|5 9 underline|10 13 fg=yellow|13 14 none");
  check("> /tmp git", "0 1 fg=yellow|2 6 underline|7 10 fg=green");
  check("if true; then ll; fi",
        "0 2 fg=yellow|3 7 fg=green|7 8 none|9 13 fg=yellow|14 16 fg=green|16 17 none|18 20 fg=yellow");
  check("echo # test\nll", "0 4 fg=green|5 11 fg=black,bold|12 14 fg=green");
  check("echo x\x1f" "0", "0 4 fg=green|5 8 none");

  check("echo \"$(git status)\"",
        "0 4 fg=green|5 20 none|5 6 fg=yellow|6 19 none|6 8 fg=magenta|8 11 fg=green|"
        "12 18 none|18 19 fg=magenta|19 20 fg=yellow");
  check("echo $(echo \"$(git)\")",
        "0 4 fg=green|5 21 none|5 21 none|5 7 fg=magenta|7 11 fg=green|12 20 none|"
        "12 13 fg=yellow|13 19 none|13 15 fg=magenta|15 18 fg=green|18 19 fg=magenta|"
        "19 20 fg=yellow|20 21 fg=magenta");
  check("echo \"雪$(函数 '好')$v\"",
        "0 4 fg=green|5 19 none|5 7 fg=yellow|7 16 none|7 9 fg=magenta|9 11 fg=green|"
        "12 15 none|12 15 fg=yellow|15 16 fg=magenta|16 19 fg=yellow|16 18 fg=cyan");
  check("echo $(git", "0 4 fg=green|5 10 none|5 10 none|5 7 fg=magenta|7 10 fg=green");
  check("echo '$(git)'", "0 4 fg=green|5 13 none|5 13 fg=yellow");
  check("echo \"x \\$(git)\"", "0 4 fg=green|5 16 none|5 16 fg=yellow|8 10 fg=cyan");
  check("echo `git`",
        "0 4 fg=green|5 10 none|5 10 none|5 6 fg=magenta|6 9 fg=green|9 10 fg=magenta");
  check("echo <(git) >(grep x)",
        "0 4 fg=green|5 11 none|5 11 none|5 7 fg=magenta|7 10 fg=green|10 11 fg=magenta|"
        "12 21 none|12 21 none|12 14 fg=magenta|14 18 fg=green|19 20 none|20 21 fg=magenta");
  check("echo $'a\\nb\\x20c'", "0 4 fg=green|5 17 none|5 17 fg=yellow|8 10 fg=cyan|11 15 fg=cyan");
  check("echo \"abc\\", "0 4 fg=green|5 10 none|5 10 fg=yellow|9 10 fg=cyan");
  check("echo $((1 + 2))", "0 4 fg=green|5 15 none");
  check("echo ${(q)foo}", "0 4 fg=green|5 14 none");
  check("(( i++ )) && git", "0 2 fg=yellow|7 9 fg=yellow|10 12 none|13 16 fg=green");
  check("x=(aa bb) git", "0 3 none|2 3 fg=yellow|3 5 none|6 8 none|8 9 fg=yellow|10 13 fg=green");
  check("[[ -f a && -d /tmp ]] && git",
        "0 2 fg=yellow|3 5 none|6 7 none|8 10 none|11 13 none|14 18 underline|"
        "19 21 fg=yellow|22 24 none|25 28 fg=green");
  check("for i in a b; do echo \"$i\"; done",
        "0 3 fg=yellow|4 5 none|6 8 none|9 10 none|11 12 none|12 13 none|14 16 fg=yellow|"
        "17 21 fg=green|22 26 none|22 26 fg=yellow|23 25 fg=cyan|26 27 none|28 32 fg=yellow");

  check("sudo --user root git", "0 4 fg=green,underline|5 11 none|12 16 none|17 20 fg=green");
  check("function foo { echo test; }",
        "0 8 fg=yellow|9 12 none|13 14 fg=yellow|15 19 fg=green|20 24 none|24 25 none|"
        "26 27 fg=yellow");
  check("case \"$x\" in foo) echo yes ;; *) echo no ;; esac",
        "0 4 fg=yellow|5 9 none|5 9 fg=yellow|6 8 fg=cyan|10 12 fg=yellow|13 16 none|"
        "16 17 fg=yellow|18 22 fg=green|23 26 none|27 29 none|30 31 none|30 31 fg=blue|"
        "31 32 fg=yellow|33 37 fg=green|38 40 none|41 43 none|44 48 fg=yellow");

  const char* path = std::getenv("PATH");
  if (path && tui::highlight("sh", "/", path, {}) != "0 2 fg=green") {
    std::cerr << "failed to resolve sh in PATH\n";
    ++failures;
  }
  return failures != 0;
}
