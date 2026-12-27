#include "highlight.h"

#include <dirent.h>
#include <sys/stat.h>
#include <unistd.h>

#include <cctype>
#include <cstdlib>
#include <string_view>
#include <unordered_map>
#include <vector>

namespace tui {
namespace {

using std::string;
using std::string_view;

constexpr auto yellow = "fg=yellow";
constexpr auto cyan = "fg=cyan";
constexpr auto blue = "fg=blue";
constexpr auto green = "fg=green";
constexpr auto prefix = "fg=green,underline";
constexpr auto unknown = "fg=red,bold";
constexpr auto plain = "none";

const std::unordered_set<string> keywords = {
    "if", "then", "elif", "else", "fi", "for", "while", "until", "do", "done",
    "case", "esac", "in", "repeat", "select", "function", "time", "nocorrect",
    "[[", "]]", "{", "}", "!"};

// Short options that consume the next word before a command.
const std::unordered_map<string, string_view> modifiers = {
    {"sudo", "Cgprtu"}, {"doas", "aCu"}, {"env", "uC"}, {"nice", "n"},
    {"exec", "a"}, {"ionice", "cn"}, {"stdbuf", "ioe"}, {"run0", "ugD"},
    {"command", ""}, {"builtin", ""}, {"noglob", ""}, {"nohup", ""},
    {"setsid", ""}, {"pkexec", ""}};

bool identifier(char c) {
  return std::isalnum(static_cast<unsigned char>(c)) || c == '_';
}

size_t assignment(string_view word) {
  if (word.empty() || !identifier(word[0]) ||
    std::isdigit(static_cast<unsigned char>(word[0]))) return 0;
  size_t i = 1;
  while (i < word.size() && identifier(word[i])) ++i;
  if (i < word.size() && word[i] == '+') ++i;
  return i < word.size() && word[i] == '=' ? i + 1 : 0;
}

// Resolve literal paths without changing cwd or reading file contents. Limit
// metadata probes across the whole line, including nested substitutions.
struct Files {
  const string& cwd;
  const string& path;
  unsigned remaining = 128;

  string absolute(const string& file) const {
    if (file == "~" || file.compare(0, 2, "~/") == 0) {
      if (const char* home = std::getenv("HOME")) return home + file.substr(1);
    }
    return file.empty() || file.front() != '/' ? cwd + "/" + file : file;
  }

  // Prefix matching is for the final word only. Never glob an input pattern
  // or enumerate an entire large directory on every keystroke.
  bool partial(const string& file, bool command = false) {
    if (file.empty() || !remaining || file.find_first_of("*?$[]{}()\x60") != string::npos)
      return false;
    const string full = absolute(file);
    const size_t split = full.rfind('/');
    const string leaf = full.substr(split + 1);
    if (leaf.empty()) return false;
    --remaining;
    DIR* dir = opendir(full.substr(0, split + 1).c_str());
    if (!dir) return false;
    bool found = false;
    for (int count = 0; count < 256 && remaining; ++count) {
      const auto* ent = readdir(dir);
      if (!ent) break;
      const string_view name = ent->d_name;
      if (name.size() <= leaf.size() || name.substr(0, leaf.size()) != leaf) continue;
      if (command) {
        struct stat st{};
        --remaining;
        if (fstatat(dirfd(dir), ent->d_name, &st, 0)) continue;
        if (!S_ISDIR(st.st_mode) && !(file.find('/') != string::npos &&
            S_ISREG(st.st_mode) && (st.st_mode & 0111))) continue;
      }
      found = true;
      break;
    }
    closedir(dir);
    return found;
  }

  bool exists(const string& file, bool final) {
    if (file.empty() || !remaining) return false;
    --remaining;
    return access(absolute(file).c_str(), F_OK) == 0 || (final && partial(file));
  }

  const char* command(const string& word, bool autocd) {
    if (word.empty()) return unknown;
    const bool explicit_path = word.find('/') != string::npos;
    size_t start = 0;
    while (remaining) {
      --remaining;
      size_t end = path.find(':', start);
      string file = word;
      if (!explicit_path && end != start && start < path.size())
        file = path.substr(start, end - start) + "/" + word;
      file = absolute(file);
      struct stat st{};
      if (stat(file.c_str(), &st) == 0) {
        if (explicit_path && autocd && S_ISDIR(st.st_mode)) return prefix;
        if (S_ISREG(st.st_mode) && access(file.c_str(), X_OK) == 0) return green;
      }
      if (explicit_path || end == string::npos) break;
      start = end + 1;
    }
    if (autocd && !explicit_path && remaining) {
      --remaining;
      struct stat st{};
      if (stat(absolute(word).c_str(), &st) == 0 && S_ISDIR(st.st_mode)) return prefix;
    }
    return unknown;
  }
};

struct Region {
  size_t begin, end;
  const char* style;
};

constexpr auto magenta = "fg=magenta";
constexpr unsigned maxDepth = 24;

bool one_of(char c, string_view set) {
  return set.find(c) != string_view::npos;
}

struct Context {
  bool command = true, target = false, optarg = false, glob = true;
  bool test = false, array = false, bracket = false, function = false;
  string modifier;
};

// Each nested shell has its own command context. All share a forward-only
// cursor, output vector and filesystem budget, including unfinished input.
struct Parser {
  const string& s;
  const std::unordered_set<string>& names;
  const ShellHints& hints;
  Files files;
  std::vector<Region> regions;
  size_t i = 0;

  char peek(size_t offset = 0) const {
    return i + offset < s.size() ? s[i + offset] : '\0';
  }

  // Reserve a base style before painting details over it. Use indices because
  // recursion can reallocate the vector. Empty spans are omitted on output.
  size_t add(size_t begin, size_t end, const char* style) {
    regions.push_back({begin, end, style});
    return regions.size() - 1;
  }

  void arithmetic(bool statement) {
    if (statement) add(i, i + 2, yellow);
    i += 2;
    size_t nesting = 0;
    while (i < s.size()) {
      if (peek() == '\\' && peek(1)) {
        i += 2;
        continue;
      }
      if (peek() == '(') ++nesting;
      else if (peek() == ')') {
        if (nesting) --nesting;
        else if (peek(1) == ')') {
          if (statement) add(i, i + 2, yellow);
          i += 2;
          return;
        }
      }
      ++i;
    }
  }

  bool substitution(unsigned depth, bool quoted) {
    char c = peek();
    if (c == '$' && peek(1) == '(' && peek(2) == '(') {
      ++i;
      arithmetic(false);
      return true;
    }
    const bool tick = c == '`';
    if (!tick && !(peek(1) == '(' && (c == '$' || (!quoted && one_of(c, "<>=")))))
      return false;
    if (depth >= maxDepth) {
      i = s.size();
      return true;
    }
    const char stop = tick ? '`' : ')';
    const size_t start = i;
    i += tick ? 1 : 2;
    const size_t base = add(start, i, plain);
    add(start, i, magenta);
    shell(stop, depth + 1);
    if (peek() == stop) {
      add(i, i + 1, magenta);
      ++i;
    }
    regions[base].end = i;
    return true;
  }

  void escape(bool ansi, string& literal) {
    const size_t start = i++;
    if (i == s.size()) {
      add(start, i, cyan);
      return;
    }
    char ch = peek();
    if (!ansi && !one_of(ch, "$`\\\"")) {
      literal += '\\';
      return;
    }
    literal += s[i++];
    const char* style = cyan;
    if (ansi && one_of(ch, "xuU")) {
      const size_t limit = i + (ch == 'x' ? 2 : ch == 'u' ? 4 : 8);
      const size_t first = i;
      while (i < limit && std::isxdigit(static_cast<unsigned char>(peek()))) ++i;
      if (i == first && i < s.size()) style = unknown;
    } else if (ansi && one_of(ch, "01234567")) {
      while (i < start + 4 && one_of(peek(), "01234567")) ++i;
    }
    add(start, i, style);
  }

  // Only simple parameters get the variable colour. Keep scanning the body of
  // complex forms for inner variables and command substitutions.
  bool parameter() {
    size_t end = i + 1;
    const bool brace = peek(1) == '{';
    if (brace) ++end;
    size_t first = end;
    if (end < s.size() && one_of(s[end], "?#@$*-")) ++end;
    else while (end < s.size() && identifier(s[end])) ++end;
    if (end == first || (brace && (end == s.size() || s[end] != '}'))) return false;
    add(i, end + brace, cyan);
    i = end + brace;
    return true;
  }

  void quote(string& literal, unsigned depth) {
    const size_t start = i;
    const bool ansi = peek() == '$';
    if (ansi) ++i;
    const char delimiter = s[i++];
    const bool expand = delimiter == '"';
    size_t span = add(start, i, yellow);
    while (i < s.size() && peek() != delimiter) {
      const size_t pos = i;
      if (peek() == '\\' && (expand || ansi)) {
        escape(ansi, literal);
      } else if (expand && (peek() == '`' || (peek() == '$' && peek(1) == '('))) {
        const bool math = peek() == '$' && peek(2) == '(';
        substitution(depth, true);
        literal.append(s, pos, i - pos);
        if (!math) {
          regions[span].end = pos;
          span = add(i, i, yellow);
        }
      } else if (expand && peek() == '$' && parameter()) {
        literal.append(s, pos, i - pos);
      } else {
        if (expand && peek() == '!' && peek(1) && !one_of(peek(1), " \t\n="))
          add(i, i + 1, blue);
        literal += s[i++];
      }
    }
    if (peek() == delimiter) ++i;
    regions[span].end = i;
  }

  // Consume a whole word, including adjacent quoted and unquoted parts.
  string word(char stop, bool glob, unsigned depth) {
    const size_t start = i;
    string literal;
    size_t braces = 0;
    while (i < s.size()) {
      const char c = peek();
      const size_t pos = i;
      if (c == stop) break;
      if (c == '\\' && peek(1)) {
        ++i;
        literal += s[i++];
      } else if (one_of(c, "\"'") || (c == '$' && peek(1) == '\'')) {
        quote(literal, depth);
      } else if ((c != '=' || i == start) && substitution(depth, false)) {
        literal.append(s, pos, i - pos);
      } else if (c == '$' && peek(1) == '{') {
        ++braces;
        literal.append(s, i, 2);
        i += 2;
      } else if (c == '}' && braces) {
        --braces;
        literal += s[i++];
      } else if (c == '(' && !braces && peek(1) != ')' &&
                 (i == start || s[i - 1] != '=') && !one_of(peek(1), " \t\n")) {
        // Glob qualifiers, e.g. **/*.cc(.N), belong to the preceding word.
        size_t end = s.find_first_of(") \t\n", i + 1);
        if (end == string::npos || s[end] != ')') break;
        literal.append(s, i, end + 1 - i);
        i = end + 1;
      } else if (!braces && one_of(c, " \t\r\n|;&<>()")) {
        break;
      } else {
        if (glob && one_of(c, "*?") && !(i > start && s[i - 1] == '$')) add(i, i + 1, blue);
        literal += s[i++];
      }
    }
    return literal;
  }

  bool redirect() {
    size_t start = i;
    if (peek() == '&' && peek(1) == '>') ++i;
    else if (std::isdigit(static_cast<unsigned char>(peek())) && one_of(peek(1), "<>")) ++i;
    if (!one_of(peek(), "<>") || peek(1) == '(') {
      i = start;
      return false;
    }
    char op = s[i++];
    if (peek() == op) ++i;
    if (one_of(peek(), "&|!") || (op == '<' && one_of(peek(), "<>"))) ++i;
    add(start, i, yellow);
    return true;
  }

  void command(Context& ctx, const string& text, Region& base, bool literal) {
    auto alias = hints.aliases.find(text);
    bool expanded = literal && alias != hints.aliases.end();
    const auto& name = expanded ? alias->second : text;
    if (expanded) base.style = name == "missing" ? unknown : green;
    else if (names.count(text)) base.style = green;
    else {
      base.style = files.command(text, hints.autocd);
      if (base.style == unknown && i == s.size() && hints.autocd && files.partial(text, true))
        base.style = "underline";
    }
    if (base.style == green && modifiers.count(name)) {
      ctx.modifier = name;
      if (name == "noglob") ctx.glob = false;
      if (!expanded) base.style = prefix;
    } else {
      ctx.command = expanded && name == "next";
      ctx.bracket = text == "[";
    }
  }

  enum class CasePart { subject, pattern, body };

  void token(Context& ctx, char stop, unsigned depth, std::vector<CasePart>& cases) {
    const size_t start = i;
    const size_t base = add(start, start, plain);
    const auto text = word(stop, ctx.glob, depth);
    if (i == start) { ++i; return; }
    Region& span = regions[base];
    span.end = i;
    const string_view raw = string_view(s).substr(start, i - start);
    size_t value = 0;
    if (ctx.target || ctx.optarg) {
      if (ctx.target && files.exists(text, i == s.size())) span.style = "underline";
      if (ctx.target) ctx.target = false;
      else ctx.optarg = false;
    } else if (ctx.command && !ctx.modifier.empty() && !text.empty() && text[0] == '-') {
      ctx.optarg = (text.size() == 2 && modifiers.at(ctx.modifier).find(text[1]) != string_view::npos)
              || (ctx.modifier == "sudo" && (text == "--user" || text == "--group"));
      if (text == "--") ctx.modifier.clear();
    } else if (ctx.command && (value = assignment(raw))) {
      const bool path = text.size() > value && files.exists(text.substr(value), i == s.size());
      const char* style = path ? "underline" : plain;
      if (start + value < i) regions.insert(regions.begin() + base + 1, {start + value, i, style});
      if (start + value == i && peek() == '(') {
        regions[base].end = i + 1;
        add(i, i + 1, yellow);
        ++i;
        ctx.array = true;
        ctx.command = false;
      }
    } else if (ctx.function && raw == "{") {
      ctx = {};
      span.style = yellow;
    } else if (!cases.empty() && cases.back() == CasePart::subject && raw == "in") {
      cases.back() = CasePart::pattern;
      span.style = yellow;
    } else if (!cases.empty() && raw == "esac" &&
               (cases.back() == CasePart::pattern || ctx.command)) {
      cases.pop_back();
      ctx.command = false;
      span.style = yellow;
    } else if (ctx.command && raw == "[[") {
      ctx.test = true;
      ctx.command = false;
      span.style = yellow;
    } else if (ctx.test && raw == "]]") {
      ctx.test = false;
      span.style = yellow;
    } else if (ctx.bracket && raw == "]") {
      span.style = green;
      ctx.bracket = false;
    } else if (ctx.command && raw == text && keywords.count(text)) {
      span.style = yellow;
      ctx.command = text != "for" && text != "select" && text != "case" && text != "function";
      ctx.optarg = text == "repeat";
      ctx.function = text == "function";
      if (text == "case") cases.push_back(CasePart::subject);
    } else if (ctx.command && raw.size() > 1 && raw.front() == '$' &&
               (identifier(raw[1]) || (raw[1] == '{' && raw.back() == '}'))) {
      // Only the shell can know which command a parameter will expand to.
      span.style = "fg=black,bold";
    } else if (ctx.command) {
      command(ctx, text, span, raw == text);
      regions.resize(base + 1);
    } else if (text.size() > 1 && text[0] == '!') {
      span.style = blue;
    } else if (!text.empty() && text[0] != '-' && files.exists(text, i == s.size())) {
      span.style = "underline";
    }
  }

  void shell(char stop, unsigned depth) {
    Context ctx;
    size_t groups = 0;
    std::vector<CasePart> cases;
    while (i < s.size()) {
      char c = peek();
      const bool pattern = !cases.empty() && cases.back() == CasePart::pattern;
      if (c == stop && (c != ')' || (!groups && !ctx.array && !pattern))) break;
      size_t start = i;
      if (one_of(c, " \t\r")) {
        ++i;
      } else if (c == '#' && hints.comments) {
        i = s.find('\n', i);
        if (i == string::npos) i = s.size();
        add(start, i, "fg=black,bold");
      } else if (pattern && one_of(c, "()|\n")) {
        if (c == ')') {
          cases.back() = CasePart::body;
          ctx = {};
        }
        if (c != '\n') add(i, i + 1, c == '|' ? plain : yellow);
        ++i;
      } else if (redirect()) {
        if (ctx.target) regions.back().style = unknown;
        ctx.target = true;
      } else if (c == '(' && peek(1) == '(' && ctx.command) {
        arithmetic(true);
        ctx.command = false;
      } else if (c == ')' && ctx.array) {
        add(i, i + 1, yellow);
        ++i;
        ctx = {};
      } else if (c == '(' && !ctx.command && peek(1) != ')' && !ctx.test) {
        token(ctx, stop, depth, cases);
      } else if (one_of(c, "\n|;&()")) {
        ++i;
        if (c == '(') ++groups;
        if (c == ')' && groups) --groups;
        if ((c == '|' && peek() == '&') || (one_of(c, "|;&") && peek() == c)) ++i;
        if (c != '\n') add(start, i, one_of(c, "()") ? yellow : plain);
        if (!ctx.test) {
          ctx = {};
          if (!cases.empty() && c == ';' && i == start + 2) {
            cases.back() = CasePart::pattern;
            ctx.command = false;
          }
        } else if (i == start + 1 && one_of(c, "&|")) {
          regions.back().style = unknown;
        }
      } else {
        token(ctx, stop, depth, cases);
      }
    }
  }
};
}  // namespace

string highlight(const string& line, const string& cwd, const string& path,
                 const std::unordered_set<string>& names, const ShellHints& hints) {
  Parser parser{line, names, hints, {cwd, path}, {}};
  parser.shell('\0', 0);
  std::vector<size_t> chars(line.size() + 1);
  for (size_t i = 0; i < line.size(); ++i)
    chars[i + 1] = chars[i] + ((line[i] & 0xc0) != 0x80);
  string result;
  for (auto r : parser.regions) {
    if (chars[r.begin] == chars[r.end]) continue;
    if (!result.empty()) result += '\x1f';
    result += std::to_string(chars[r.begin]) + " " + std::to_string(chars[r.end]) + " " + r.style;
  }
  return result;
}
}  // namespace tui
