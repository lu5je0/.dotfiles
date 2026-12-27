# Run in a terminal with zsh -df zsh/tests/autopair.zsh
if [[ ! -o interactive ]]; then
  exec zsh -dfi -c 'source "$1"' test-autopair "$0"
fi

bindkey -v
source "${0:A:h:h}/autopair.zsh" || exit 1

# Feed ZLE real key sequences. Capture both sides of the cursor before accepting.
typeset -i count=0
_test_init() {
  zle -U "$keys"$'\x18\x10'
}
_test_capture() {
  actual_left=$LBUFFER
  actual_right=$RBUFFER
  BUFFER=''
  zle .accept-line
}
zle -N zle-line-init _test_init
zle -N _test_capture
bindkey -M viins '^X^P' _test_capture

check() {
  local keys=$1 value='' actual_left actual_right
  vared value || exit 1
  if [[ $actual_left != "$2" || $actual_right != "$3" ]]; then
    print -ru2 -- "FAIL ${(qqqq)keys} got ${(qqqq)actual_left} | ${(qqqq)actual_right}, expected ${(qqqq)2} | ${(qqqq)3}"
    exit 1
  fi
  (( ++count ))
}

check '(' '(' ')'
check '({[' '({[' ']})'
check '({[]})' '({[]})' ''
check '( ' '( ' ' )'
check $'( \x7f' '(' ')'
check $'(\x08' '' ''
check $'[\x17' '' ''
check $'echo word\x17' 'echo ' ''
check 'echo "x"' 'echo "x"' ''
check "echo '" "echo '" "'"
check '`' '`' '`'
check "can't" "can't" ''
check 'echo \"' 'echo \"' ''
check $'中文\x7f' '中' ''
check 'git ' 'git ' ''
check $'abc\e[D(' 'ab(' 'c'
print -r -- "PASS $count ZLE cases"
