# Local viins widgets adapted from hlissner/zsh-autopair (license below).
# Keep the common space/backspace paths entirely inside ZLE.
typeset -gA _pair_close=(
  '(' ')' '[' ']' '{' '}' '"' '"' "'" "'" '`' '`' ' ' ' '
)

_pair_balanced() {
  local lhs="${LBUFFER//\\$1}" rhs="${RBUFFER//\\$2}"
  local -i opens=${#lhs//[^$1]} closes=${#rhs//[^$2]}
  if [[ $1 == $2 ]]; then
    (( (opens + closes) % 2 == 0 ))
  else
    (( opens -= ${#lhs//[^$2]}, closes -= ${#rhs//[^$1]} ))
    (( closes <= 0 || opens >= closes ))
  fi
}

autopair-insert() {
  if [[ $KEYS == ' ' ]]; then
    if [[ $RBUFFER[1] == (']'|'}'|')') && $LBUFFER[-1] == (''|'['|'{'|'(') ]]; then
      LBUFFER+=' '
      RBUFFER=" $RBUFFER"
    else
      zle .self-insert
    fi
    return
  fi

  local close=$_pair_close[$KEYS] left=$LBUFFER[-1] right=$RBUFFER[1]
  if ! _pair_balanced "$KEYS" "$close"; then
    zle .self-insert
  elif [[ $KEYS == "$close" && $right == "$close" && -n $left && $left != '\' ]]; then
    zle .forward-char
  elif [[ $left =~ '[.:/\\!]' || $right =~ '[[{(<,.:?/%$!a-zA-Z0-9]' ||
          ( $KEYS == "$close" && ( $left == "$KEYS" || $left =~ '[]})a-zA-Z0-9]' ) ) ]]; then
    zle .self-insert
  else
    LBUFFER+=$KEYS
    RBUFFER="$close$RBUFFER"
  fi
}

autopair-close() {
  if [[ -n $LBUFFER && $LBUFFER[-1] != '\' && $RBUFFER[1] == "$KEYS" ]]; then
    zle .forward-char
  else
    zle .self-insert
  fi
}

_pair_delete_right() {
  local left=$LBUFFER[-1] right=$RBUFFER[1]
  [[ $_pair_close[$left] == "$right" ]] || return
  if [[ $left == ' ' ]]; then
    # Collapse matching padding only inside brackets.
    local match mbegin mend
    [[ $LBUFFER =~ '[^{([] +$' || $RBUFFER =~ '^ +[^]})]' ]] && return
    [[ $LBUFFER =~ "[^'\"]([[:blank:]]+)$" && $RBUFFER == "$match[1]"* ]] || return
  elif [[ $left == "$right" ]]; then
    _pair_balanced "$left" "$right" || return
  fi
  RBUFFER=${RBUFFER:1}
}

autopair-delete() {
  [[ -n $RBUFFER && -n $LBUFFER ]] && _pair_delete_right
  zle .backward-delete-char
}

autopair-delete-word() {
  [[ -n $RBUFFER && -n $LBUFFER ]] && _pair_delete_right
  zle .backward-kill-word
}

() {
  local key
  for key in autopair-insert autopair-close autopair-delete autopair-delete-word; do
    zle -N "$key"
  done
  for key in "${(@k)_pair_close}"; do
    bindkey -M viins "$key" autopair-insert
    bindkey -M isearch "$key" self-insert
  done
  for key in ')' ']' '}'; do
    bindkey -M viins "$key" autopair-close
    bindkey -M isearch "$key" self-insert
  done
  for key in '^?' '^H'; do
    bindkey -M viins "$key" autopair-delete
    bindkey -M isearch "$key" backward-delete-char
  done
  bindkey -M viins '^W' autopair-delete-word
  bindkey -M isearch '^W' backward-delete-word
}

# The MIT License (MIT)
#
# Copyright (c) 2016-24 Henrik Lissner.
#
# Permission is hereby granted, free of charge, to any person obtaining
# a copy of this software and associated documentation files (the
# "Software"), to deal in the Software without restriction, including
# without limitation the rights to use, copy, modify, merge, publish,
# distribute, sublicense, and/or sell copies of the Software, and to
# permit persons to whom the Software is furnished to do so, subject to
# the following conditions:
#
# The above copyright notice and this permission notice shall be
# included in all copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
# EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
# MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
# IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY
# CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
# TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE
# SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
