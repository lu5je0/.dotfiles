# Run with zsh -df module/tui-bridge/tests/test-zsh-cache.zsh
# Use a private socket so no frame can reach the user's tui-bridge service.
if [[ ! -o interactive ]]; then
  exec zsh -dfi -c 'source "$1"' test-zsh-cache "$0"
fi
die() { print -ru2 -- "FAIL $1 (line $funcfiletrace[1])"; exit 1 }
zmodload zsh/net/socket || die socket
OSTYPE=linux-gnu  # Always use the isolated XDG socket, including on macOS.
export XDG_RUNTIME_DIR=$(mktemp -d) || die mktemp
[[ -d "$XDG_RUNTIME_DIR" ]] || die runtime
mkdir "$XDG_RUNTIME_DIR/tui-bridge" || die mkdir
socket=$XDG_RUNTIME_DIR/tui-bridge/socket
trap '[[ ! -S $socket ]] || unlink "$socket"; rmdir "$XDG_RUNTIME_DIR/tui-bridge" "$XDG_RUNTIME_DIR"' EXIT
zsocket -l "$socket" || die listen
listener=$REPLY
@zinit-register-annex() { [[ $2 == hook:atload-<-> ]] && on_load=$3 }
source "${0:A:h:h:h:h}/zsh/tui-bridge.zsh" || die source
zsocket -a $listener || die accept
peer=$REPLY

sync_frame() {
  local -i hits=$_tui_meta_hits misses=$_tui_meta_misses
  local chunk raw='' us=$'\x1f' rs=$'\x1e'
  _tui_sync "${2:-on}" "${3:-on}" || die sync
  while [[ $raw != *"$rs"N"$us"*"$rs" ]]; do
    sysread -t 1 -i $peer chunk || die read
    raw+=$chunk
  done
  [[ $raw == "C$us$PWD$us$PATH$rs"N"$us"* && $raw != *demo_secret* ]] || die frame
  frame=${raw#*"$rs"N"$us"}
  frame=$us${frame%$rs}$us
  if [[ $1 == hit ]]; then
    (( _tui_meta_hits == hits+1 && _tui_meta_misses == misses )) || die hit
  else
    (( _tui_meta_hits == hits && _tui_meta_misses == misses+1 )) || die miss
  fi
}

alias demo_cmd='sudo ' demo_chain=demo_cmd demo_safe='echo demo_secret'
sync_frame miss
[[ $frame == *$'\x1dsudo\x1ddemo_chain\x1f'* ]] || die chain
first=$frame
sync_frame hit
[[ $frame == "$first" ]] || die cached
_tui_close
exec {peer}>&-
_tui_connect || die reconnect
zsocket -a $listener || die accept
peer=$REPLY
sync_frame hit
[[ $frame == "$first" ]] || die replay
cd "$XDG_RUNTIME_DIR" || die cd
sync_frame hit
[[ $frame == "$first" ]] || die directory
cd -q - || die return
sync_frame hit
[[ $frame == "$first" ]] || die return-frame
alias demo_cmd='noglob'
sync_frame miss
[[ $frame == *$'\x1dnoglob\x1ddemo_chain\x1f'* ]] || die redefined
unalias demo_cmd
sync_frame miss
[[ $frame == *$'\x1dmissing\x1ddemo_chain\x1f'* ]] || die missing
demo_cmd() { :; }
sync_frame miss
[[ $frame == *$'\x1dplain\x1ddemo_chain\x1f'* ]] || die function
unfunction demo_cmd
other_cmd() { :; }
sync_frame miss
[[ $frame == *$'\x1fother_cmd\x1f'* && $frame != *$'\x1fdemo_cmd\x1f'* ]] || die replaced
hash demo_cmd=/bin/sh
sync_frame miss
[[ $frame == *$'\x1dplain\x1ddemo_chain\x1f'* ]] || die hash
unhash demo_cmd
sync_frame miss
[[ $frame == *$'\x1dmissing\x1ddemo_chain\x1f'* ]] || die unhash
disable whence
sync_frame miss
[[ $frame != *$'\x1fwhence\x1f'* ]] || die disable
enable whence
sync_frame miss
[[ $frame == *$'\x1fwhence\x1f'* ]] || die enable
PATH=$XDG_RUNTIME_DIR:$PATH
sync_frame miss
sync_frame miss off off
[[ $frame == *$'\x1dno-comments\x1f'* && $frame == *$'\x1dno-autocd\x1f'* ]] || die options
sync_frame hit off off
sync_frame miss
[[ $frame != *$'\x1dno-comments\x1f'* && $frame != *$'\x1dno-autocd\x1f'* ]] || die reset

# A block starting with a dash must not be parsed as a syswrite option.
() {
  local -a _tui_frames=( 'head' '-test' )
  local part data=''
  _tui_send || die leading-dash
  while [[ $#data -lt 9 ]]; do
    sysread -t 1 -i $peer part || die leading-dash-read
    data+=$part
  done
  [[ $data == 'head-test' ]] || die leading-dash-content
}

# The peer reads after each send. Fit both multi-block frames in macOS's 8 KiB socket buffer.
saved_path=$PATH
PATH=/bin:/usr/bin:${(pl:4096::x:)""}
sync_frame miss
long_frame=$frame
(( $#_tui_frames > 1 )) || die short
# H42 and US take four bytes, so 测 straddles the 4096-byte boundary.
payload=${(pl:4091::x:)""}测
_tui_send H42 "$payload" || die long-send
raw=''
while [[ $raw != *$'\x1e' ]]; do
  sysread -t 1 -i $peer chunk || die long-read
  raw+=$chunk
done
[[ $raw == $'H42\x1f'"$payload"$'\x1e' ]] || die long-frame
sync_frame hit
[[ $frame == "$long_frame" ]] || die overwritten
PATH=$saved_path
sync_frame miss
alias demo_null=$'echo demo_secret\0ls'
sync_frame miss
alias demo_null=$'echo demo_secret\0cd'
sync_frame miss

# 模拟同批加载的函数和别名，旧的高亮请求仍在途中。
(
  # 两种异步回调都要保留 LASTWIDGET，否则会打断连续的 Ctrl+D。
  handler=( ${(z)"$(zle -F -L $_tui_fd)"} )
  [[ $handler[3] == $_tui_fd ]] || die fd-widget
  zle() {
    (( $# )) || return 0
    [[ $2 == -f && $3 == nolast ]] || die last-widget
    case $1 in
      _tui_refresh) _tui_refresh ;;
      _tui_receive) _tui_receive "$argv[-1]" ;;
      *) die unexpected-widget ;;
    esac
  }
  [[ -n $on_load ]] || die atload
  BUFFER=late_cmd
  _tui_highlight
  old=$_tui_busy
  sysread -t 1 -i $peer chunk || die first-request
  [[ $chunk == H$old$'\x1flate_cmd\x1e' ]] || die first-buffer
  ZINIT_RUN=(functions aliases)
  late_cmd() { :; }
  "$on_load"
  (( _tui_seq == old )) || die early-refresh
  ZINIT_RUN=(aliases)
  alias late_alias='late_cmd demo_secret'
  "$on_load"
  syswrite -o $peer -- H$old$'\x1f0 8 fg=red,bold\x1e' || die reply
  "$handler[-1]" $_tui_fd
  (( _tui_busy > old )) || die stale-highlight
  raw=''
  while [[ $raw != *$'\x1e'H$_tui_busy$'\x1flate_cmd\x1e' ]]; do
    sysread -t 1 -i $peer chunk || die refresh-read
    raw+=$chunk
  done
  [[ $raw == C*$'\x1eN\x1f'* && $raw == *$'\x1flate_cmd\x1f'* &&
     $raw == *$'\x1dplain\x1dlate_alias'* && $raw != *demo_secret* ]] || die refresh-names
) || die delayed-load
_tui_close
exec {peer}>&-
exec {listener}>&-
print -r -- "PASS Zsh metadata invalidation, reconnect, private payload and counters"
