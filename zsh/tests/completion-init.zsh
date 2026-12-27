# Run with zsh -df zsh/tests/completion-init.zsh
emulate -L zsh
setopt err_exit extendedglob
local root script=${0:A:h:h}/completion-init.zsh
root=$(mktemp -d) || exit 1
trap 'command rm -rf -- "$root"' EXIT
mkdir -p "$root"/{plugins,one,two,cache,.dotfiles/zsh/completions}
local custom="$root/.dotfiles/zsh/completions/_personal_demo"
print '#compdef demo_before' > "$custom"
print '#compdef demo' > "$root/one/_first"
print '#compdef demo' > "$root/two/_second"

# 每个新进程只模拟 Zinit 的延迟加载，使用真正的 compinit。
check() {
  HOME=$root ZDOTDIR=$root XDG_CACHE_HOME="$root/cache" zsh -dfc '
    setopt extendedglob
    umask 002
    typeset -A ZINIT=(COMPLETIONS_DIR "$HOME/plugins")
    zinit() {
      if [[ $1 == ice ]]; then
        hook=${argv[-1]#atload=}
      elif [[ $2 == zsh-users/zsh-completions ]]; then
        fpath=("$HOME"/${^dirs} $fpath)
        "$hook"
      fi
    }
    zicdreplay() { compdef _test_replay test-replay }
    dirs=( "${(@s:,:)2}" )
    if [[ $6 == kitty ]]; then
      fpath=("$HOME/kitty/shell-integration/zsh/completions" $fpath)
    fi
    compaudit() { print called >> "$HOME/audit"; return 1 }
    source "$1" || exit 1
    print -r -- "$_comp_dumpfile" >| "$HOME/result"
    if [[ $6 == kitty ]]; then
      [[ $_comps[dotfiles_kitty_test] == _kitty && $_comps[kitten] == _kitty ]] || exit 4
    else
      [[ -z $_comps[dotfiles_kitty_test] ]] || exit 5
    fi
    if [[ $7 == force ]]; then
      print "#compdef demo_manual" >| "$HOME/one/_first"
      before="$FPATH"
      comprefresh || exit 7
      [[ -z $_comps[demo] && $_comps[demo_manual] == _first && $before == "$FPATH" ]] || exit 8
    elif [[ $7 == manual ]]; then
      [[ -z $_comps[demo] && $_comps[demo_manual] == _first ]] || exit 9
    else
      [[ $_comps[demo] == "$3" ]] || exit 2
    fi
    [[ $_comps[$4] == _personal_demo && -z $_comps[$5] ]] || exit 3
    [[ $_comps[nix] == _nix-profile &&
       $_comps[test-replay] == _test_replay && $(umask) == 002 ]] || exit 2
  ' check "$script" "$1" "$2" "$active" "$inactive" "${3:-plain}" "$4" </dev/null
}

local active=demo_before inactive=demo_second
check one _first
local dump=$(<"$root/result")
[[ $dump == "$root/cache/zsh/compinit/zcompdump-$ZSH_VERSION"-<->-<-> ]]
[[ -s $dump && -s $dump.zwc && -s $dump.stamp ]]
zmodload -F zsh/stat b:zstat
zstat -A first +inode -- "$dump" "$dump.zwc" "$dump.stamp"
# 同一个 TERM 下交替加载两种 fpath，两个缓存都应复用，补全映射不能串用。
local kitty="$root/kitty/shell-integration/zsh/completions"
mkdir -p "$kitty"
print '#compdef kitty dotfiles_kitty_test' > "$kitty/_kitty"
check one _first kitty
local kitty_dump=$(<"$root/result")
[[ $kitty_dump != $dump ]]
zstat -A kitty_first +inode -- "$kitty_dump"{,.zwc,.stamp}
check one _first
check one _first kitty
zstat -A kitty_second +inode -- "$kitty_dump"{,.zwc,.stamp}
[[ $kitty_first == "$kitty_second" ]]

# SSH 重传相同内容，或只改函数体，都只更新标记。
zstat -A original +inode -- "$kitty_dump"{,.zwc}
cp "$kitty/_kitty" "$root/replacement"
mv "$root/replacement" "$kitty/_kitty"
check one _first kitty
print 'return 0' >> "$kitty/_kitty"
touch "$kitty/ignored"
check one _first kitty
zstat -A after +inode -- "$kitty_dump"{,.zwc}
[[ $original == "$after" ]]
print '#compdef kitty dotfiles_kitty_test extra_test' > "$root/replacement"
mv "$root/replacement" "$kitty/_kitty"
check one _first kitty
grep -q extra_test "$kitty_dump"

# 任意终端都按目录及优先级区分。切换 TERM 不应影响复用。
check one,two _first
local forward=$(<"$root/result")
check two,one _second
local reverse=$(<"$root/result")
[[ $forward != $reverse && $forward != $kitty_dump && $reverse != $kitty_dump ]]
zstat -A ordered +inode -- "$forward"{,.zwc,.stamp} "$reverse"{,.zwc,.stamp}
TERM=xterm-256color check one,two _first
[[ $(<"$root/result") == $forward ]]
TERM=screen-256color check two,one _second
[[ $(<"$root/result") == $reverse ]]
zstat -A reused +inode -- "$forward"{,.zwc,.stamp} "$reverse"{,.zwc,.stamp}
[[ $ordered == "$reused" ]]

# 原地修改函数体应复用缓存，替换等长的首行声明应移除旧映射。
print 'return 0' >> "$custom"
check one _first
zstat -A second +inode -- "$dump" "$dump.zwc" "$dump.stamp"
[[ $first == "$second" ]]
active=demo_second inactive=demo_before
print '#compdef demo_second' > "$custom"
print 'return 0' >> "$custom"
check one _first
check one _first
touch -t 200001010000 "$dump.stamp"
check one _first
[[ -n "$dump.stamp"(#qNmh-24) ]]
check two _second
local other=$(<"$root/result")
[[ $other != $dump ]]
print '#compdef added' > "$root/two/_added"
check two _second
grep -q _added "$other"
mv "$root/two/_second" "$root/two/_renamed"
check two _renamed
# 权限变动不触发 fpath 审计或重建，缓存文件权限仍独立检查。
zstat -A original +inode -- "$other"{,.zwc}
chmod 777 "$root/two"
check two _renamed
chmod 700 "$root/two"
check two _renamed
zstat -A after +inode -- "$other"{,.zwc}
[[ $original == "$after" && ! -e $root/audit ]]
# 当天只运行一次。模拟次日启动，过期组应整组删除，活跃组按使用时间保留。
local cache=${dump:h} expired=200001010000
local marker="$cache/.cleanup-$(date +%Y%m%d)"
local legacy="$cache/zcompdump-5.8-7-123"
local orphan="$cache/zcompdump-5.9-8-123"
local unrelated="$cache/other-5.8-7-123.stamp"
local link="$cache/zcompdump-5.8-7-456.stamp"
[[ -f $marker && ! -e $root/.zcompdump ]]
touch -t $expired "$forward.stamp" "$legacy"{,.zwc,.stamp} "$orphan"{,.zwc} "$unrelated"   "$cache/.cleanup-20000101" "$reverse"{,.zwc}
ln -s "$unrelated" "$link"
check one _first
[[ -e $forward.stamp && -e $legacy.stamp ]]
rm -- "$marker"
touch -t $expired "$dump.stamp"
check one _first
# 清理与交互式启动并行，给后台任务留出完成时间。
repeat 100; do
  [[ -f $marker && ! -e $forward.stamp && ! -e $cache/.cleanup-20000101 ]] && break
  sleep 0.02
done
local -a removed=( "$forward"{,.zwc,.stamp,.lock}(N) "$legacy"{,.zwc,.stamp}(N) "$orphan"{,.zwc}(N) )
[[ $#removed == 0 && -f $marker && ! -e $cache/.cleanup-20000101 ]]
[[ -f $unrelated && -L $link && -s $reverse && -s $reverse.zwc && -s $reverse.stamp ]]
[[ -s $dump && -s $dump.zwc && -n "$dump.stamp"(#qNmh-24) ]]
check two,one _renamed

# 手动强制刷新当前映射，其他 fpath 的缓存保持不变。
zstat -A original +inode -- "$kitty_dump"{,.zwc,.stamp}
check one _first plain force
check one _first plain manual
zstat -A after +inode -- "$kitty_dump"{,.zwc,.stamp}
[[ $original == "$after" ]]
print '#compdef demo' > "$root/replacement"
mv "$root/replacement" "$root/one/_first"

# 模拟同一终端在第 59 分钟和满 1 小时后检查补全函数。
HOME=$root ZDOTDIR=$root XDG_CACHE_HOME="$root/cache" zsh -dfc '
  setopt err_exit
  typeset -A ZINIT=(COMPLETIONS_DIR "$HOME/plugins")
  zinit() { : }
  zicdreplay() { compdef _test_replay test-replay }
  personal=$HOME/.dotfiles/zsh/completions
  write_demo() {
    print -rl -- "#compdef $1" "demo_value=$2" >| "$personal/_personal_demo"
  }
  write_demo demo_second v1
  source "$1"
  _dotfiles_compinit
  [[ $precmd_functions[(I)_dotfiles_compinit_hourly] -gt 0 ]]
  _personal_demo
  [[ $demo_value == v1 ]]
  zstat -A original +inode -- "$_comp_dumpfile"{,.zwc,.stamp}
  write_demo demo_second v2
  (( _dotfiles_compinit_checked -= 59 * 60 ))
  _dotfiles_compinit_hourly
  _personal_demo
  [[ $demo_value == v1 ]]

  (( _dotfiles_compinit_checked -= 60 ))
  _dotfiles_compinit_hourly
  _personal_demo
  [[ $demo_value == v2 ]]
  zstat -A after +inode -- "$_comp_dumpfile"{,.zwc,.stamp}
  [[ $original == "$after" ]]

  write_demo demo_second v3
  _dotfiles_compinit_hourly
  _personal_demo
  [[ $demo_value == v2 ]]
  comprefresh
  _personal_demo
  [[ $demo_value == v3 && $_comps[test-replay] == _test_replay ]]
  write_demo demo_third v4
  (( _dotfiles_compinit_checked -= 3600 ))
  _dotfiles_compinit_hourly
  _personal_demo
  [[ $demo_value == v4 && -z $_comps[demo_second] && $_comps[demo_third] == _personal_demo ]]
  [[ $precmd_functions[(i)_dotfiles_compinit_hourly] == $precmd_functions[(I)_dotfiles_compinit_hourly] ]]
  write_demo demo_second v5
' hourly "$script" </dev/null

# 暂停编译，验证交互式终端可以在发布缓存前返回。
cat > "$root/interactive.zsh" <<'ZSH'
emulate -L zsh
setopt err_exit
typeset -A ZINIT=(COMPLETIONS_DIR "$HOME/plugins")
zinit() { : }
zicdreplay() { print done >| "$HOME/replayed"; compdef _test_replay test-replay }
source "$1"
fpath=("$HOME/one" $fpath)
mode=$2
zcompile() {
  print -r -- "$mode" >> "$HOME/builds"
  [[ $mode != fail ]] || return 1
  repeat 500; do
    [[ -e $HOME/release ]] && break
    sleep 0.02
  done
  builtin zcompile "$@"
}
_dotfiles_compinit
if [[ $mode == cold* ]]; then
  [[ -z $_comp_dumpfile && ! -e $_dotfiles_compinit_pending.stamp && ! -e $HOME/replayed ]]
else
  [[ $_comps[demo_second] == _personal_demo && -z $_comps[demo_async] ]]
fi
_dotfiles_compinit_adopt
[[ -n $_dotfiles_compinit_pending ]]
if [[ $mode == fail ]]; then
  _dotfiles_compinit_deadline=0
  _dotfiles_compinit_adopt
  [[ -z $_dotfiles_compinit_pending && $_comps[demo_second] == _personal_demo ]]
  exit 0
fi
print ready > "$HOME/$mode.ready"
repeat 500; do
  _dotfiles_compinit_adopt
  [[ -z $_dotfiles_compinit_pending ]] && break
  sleep 0.02
done
[[ -z $_dotfiles_compinit_pending && -z $_comps[demo_second] &&
   $_comps[demo_async] == _personal_demo && $_comps[nix] == _nix-profile &&
   $_comps[test-replay] == _test_replay ]]
ZSH
interactive_check() {
  HOME=$root ZDOTDIR=$root XDG_CACHE_HOME="$interactive_cache" \
    zsh -dfi "$root/interactive.zsh" "$script" "$1" </dev/null
}
# 在前面的测试后先确保该环境有可用的旧缓存。
check one _first
print '#compdef demo_async' > "$custom"
zstat -A original +inode -- "$dump"{,.zwc,.stamp}
local interactive_cache=$root/cache
interactive_check fail
repeat 500; do
  [[ -s $root/builds && -z "$dump".<->.<->(#qN/) ]] && break
  sleep 0.02
done
[[ $(<"$root/builds") == fail ]]
zstat -A after +inode -- "$dump"{,.zwc,.stamp}
[[ $original == "$after" ]]

# 全新环境和有旧映射的环境都不等待编译，两个窗口只生成一次。
local state first_pid second_pid
for state in warm cold; do
  if [[ $state == cold ]]; then
    interactive_cache=$root/cold-cache
    rm -- "$root/replayed" "$root/release"
  fi
  interactive_check ${state}1 &
  first_pid=$!
  interactive_check ${state}2 &
  second_pid=$!
  repeat 500; do
    [[ -f $root/${state}1.ready && -f $root/${state}2.ready ]] && break
    sleep 0.02
  done
  [[ -f $root/${state}1.ready && -f $root/${state}2.ready ]]
  touch "$root/release"
  wait "$first_pid"
  wait "$second_pid"
done
local -a builds=( "${(@f)$(<"$root/builds")}" )
[[ $#builds == 3 && $builds[2] == warm* && $builds[3] == cold* ]]
active=demo_async inactive=demo_second
check one _first

# 缓存目录不安全时仍应注册补全，不写入缓存。
chmod 777 "$cache"
check one _first
[[ $(<"$root/result") == /dev/null && ! -e $root/.zcompdump ]]
[[ ! -e $root/audit ]]
print 'PASS cold start, ordered fpath isolation, cross-terminal reuse, body-only reuse, in-place #compdef edit, SSH replacement, manual and hourly body refresh, no compaudit, directory replacement, rename, permissions, daily cleanup, retention, async cold start, async refresh, concurrent windows and failure recovery'
