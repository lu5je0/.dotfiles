# 双行提示符。Git 状态由独立的 gitstatusd 异步更新。
[[ -o interactive ]] || return 0
autoload -Uz add-zsh-hook add-zle-hook-widget
zmodload zsh/datetime || return 1

# Git 后端不可用时，目录、耗时和编辑模式仍正常显示。
typeset -gi _lu_has_git=0
if (( $+functions[gitstatus_start] )) && gitstatus_start -s -1 -u -1 -c -1 -d -1 LU_PROMPT; then
  _lu_has_git=1
fi

typeset -g _lu_git='' _lu_git_dir='' _lu_top='' _lu_mark='>'
typeset -gi _lu_generation=0 _lu_pending=0 _lu_columns=0
typeset -gF _lu_started=0
typeset -g _lu_info='' _lu_clock=''

_lu_format_git() {
  emulate -L zsh
  _lu_git=''
  [[ $VCS_STATUS_RESULT == ok-* && $VCS_STATUS_WORKDIR != "$HOME" ]] || return 0
  local ref=$VCS_STATUS_LOCAL_BRANCH
  [[ -n $ref ]] || ref=${VCS_STATUS_TAG:+#${VCS_STATUS_TAG}}
  [[ -n $ref ]] || ref="@${VCS_STATUS_COMMIT[1,8]}"
  (( $#ref > 32 )) && ref[13,-13]='..'
  if [[ -n $VCS_STATUS_REMOTE_BRANCH && $VCS_STATUS_REMOTE_BRANCH != "$VCS_STATUS_LOCAL_BRANCH" ]]; then
    ref+=":$VCS_STATUS_REMOTE_BRANCH"
  fi
  # Git 引用可能含有 % 和 shell 元字符，作为普通文字插入提示符。
  ref=${(V)ref}
  local out="%70F${ref//\%/%%}"
  [[ $VCS_STATUS_COMMIT_SUMMARY == (|*[^[:alnum:]])(wip|WIP)(|[^[:alnum:]]*) ]] && out+=' %178Fwip'
  (( VCS_STATUS_COMMITS_BEHIND )) && out+=" %70F<$VCS_STATUS_COMMITS_BEHIND"
  (( VCS_STATUS_COMMITS_AHEAD )) && out+=" %70F>$VCS_STATUS_COMMITS_AHEAD"
  (( VCS_STATUS_PUSH_COMMITS_BEHIND )) && out+=" %70F<-$VCS_STATUS_PUSH_COMMITS_BEHIND"
  (( VCS_STATUS_PUSH_COMMITS_AHEAD )) && out+=" %70F->$VCS_STATUS_PUSH_COMMITS_AHEAD"
  (( VCS_STATUS_STASHES )) && out+=" %70F*$VCS_STATUS_STASHES"
  [[ -n $VCS_STATUS_ACTION ]] && out+=" %196F$VCS_STATUS_ACTION"
  (( VCS_STATUS_NUM_CONFLICTED )) && out+=" %196F~$VCS_STATUS_NUM_CONFLICTED"
  (( VCS_STATUS_NUM_STAGED )) && out+=" %178F+$VCS_STATUS_NUM_STAGED"
  (( VCS_STATUS_NUM_UNSTAGED )) && out+=" %178F!$VCS_STATUS_NUM_UNSTAGED"
  (( VCS_STATUS_NUM_UNTRACKED )) && out+=" %39F?$VCS_STATUS_NUM_UNTRACKED"
  _lu_git="$out%f "
}

# 同一时间最多查询一次。快速切换目录时，旧结果不能覆盖新提示符。
_lu_git_query() {
  (( _lu_has_git && ! _lu_pending )) || return 0
  _lu_pending=$_lu_generation
  if ! gitstatus_query -d "$PWD" -t 0 -c _lu_git_done LU_PROMPT; then
    _lu_pending=0
    _lu_git=''
  elif [[ $VCS_STATUS_RESULT != tout ]]; then
    _lu_pending=0
    _lu_format_git
  fi
}

_lu_git_done() {
  emulate -L zsh
  local request=$_lu_pending before=$_lu_git
  _lu_pending=0
  if (( request != _lu_generation )); then
    _lu_git_query
    return 0
  fi
  [[ $_lu_git_dir == "$PWD" ]] || return 0
  _lu_format_git
  if [[ $_lu_git != "$before" ]] && zle; then
    _lu_layout
    zle reset-prompt
  fi
}

# 计算可见列数，忽略颜色控制符，保留中文等宽字符的实际宽度。
_lu_width() {
  emulate -L zsh -o extendedglob
  local text=${(%)1}
  text=${text//$'\e'\[[0-9\;]##m/}
  REPLY=${(m)#text}
}

_lu_layout() {
  emulate -L zsh
  local prefix='%F{#83A598}# %F{#689D6A}%n %F{#A89984}@ %F{#98971A}%m%f '
  local right="$_lu_info$_lu_git%F{#A89984}$_lu_clock%f" left REPLY
  local -i cols=$(( COLUMNS > 1 ? COLUMNS-1 : 1 )) room gap
  _lu_columns=$COLUMNS
  _lu_width "$prefix"
  room=$(( cols-REPLY ))
  if (( room < 12 )); then
    prefix=''
    room=$cols
  fi
  _lu_width "$right"
  if (( room < REPLY+14 )); then
    right=${_lu_git% }
    _lu_width "$right"
  fi
  if [[ -n $right ]] && (( room >= REPLY+14 )); then
    (( room -= REPLY+2 ))
  else
    right=''
  fi
  (( room > 80 )) && room=80
  left="$prefix%F{#FABD2F}%${room}<..<%~%<<%f"
  _lu_top=$left
  (( _lu_generation > 1 )) && _lu_top=$'\n'$_lu_top
  if [[ -n $right ]]; then
    _lu_width "$left $right "
    gap=$(( cols-REPLY ))
    (( gap >= 0 )) && _lu_top+=" %240F${(pl:$gap::.:)""}%f $right"
  fi
  return 0
}

_lu_preexec() {
  _lu_started=$EPOCHREALTIME
}

_lu_precmd() {
  local rc=$? pipeline="${(j:|:)pipestatus}"
  emulate -L zsh
  local -F elapsed=$(( EPOCHREALTIME-_lu_started ))
  local duration env_name
  _lu_clock=${(%):-%*}
  _lu_mark='>'
  _lu_info=''
  if [[ $pipeline == *'|'* && $pipeline == *[1-9]* ]]; then
    (( rc )) && _lu_info="%160Ferr $pipeline%f " || _lu_info="%70Fok $pipeline%f "
  elif (( rc > 128 && rc < 128 + $#signals )); then
    _lu_info="%160F${signals[rc-127]}%f "
  fi
  if (( _lu_started && elapsed >= 0.001 )); then
    if (( elapsed >= 1 )); then
      printf -v duration '%.1fs' "$elapsed"
    else
      printf -v duration '%.1fms' $(( elapsed*1000 ))
    fi
    _lu_info+="%101F$duration%f "
  fi
  _lu_started=0
  (( ${#jobstates} )) && _lu_info+='%70F%%%f '
  [[ -n $DIRENV_DIR ]] && _lu_info+='%178Fdirenv%f '
  env_name=${VIRTUAL_ENV:t}
  [[ -n $env_name ]] || env_name=${CONDA_DEFAULT_ENV:t}
  if [[ -n $env_name ]]; then
    env_name=${(V)env_name}
    _lu_info+="%37F${env_name//\%/%%}%f "
  fi
  if [[ -n $IN_NIX_SHELL && $IN_NIX_SHELL != 0 ]]; then
    _lu_info+="%74Fnix ${IN_NIX_SHELL//\%/%%}%f "
  fi
  [[ -n $http_proxy$https_proxy$all_proxy$HTTP_PROXY$HTTPS_PROXY$ALL_PROXY ]] &&
    _lu_info+='%F{#689D6A}proxy%f '

  (( ++_lu_generation ))
  [[ $_lu_git_dir == "$PWD" ]] || _lu_git=''
  _lu_git_dir=$PWD
  _lu_git_query
  _lu_layout
  [[ $TERM == dumb ]] || print -rn -- $'\e]0;'"${(V)HOST}"$'\a'
}

# 重绘时只检查编辑模式和窗口宽度，不解析输入的命令，也不访问文件系统。
_lu_redraw() {
  local mark='>'
  if [[ $KEYMAP == vicmd || $KEYMAP == visual ]]; then
    mark='<'
    (( REGION_ACTIVE )) && mark=V
  elif [[ $ZLE_STATE == *overwrite* ]]; then
    mark='^'
  fi
  [[ $_lu_mark == "$mark" && $_lu_columns == "$COLUMNS" ]] && return 0
  _lu_mark=$mark
  (( _lu_columns == COLUMNS )) || _lu_layout
  zle reset-prompt
}

# 窗口改变时立即重算首行，避免等到下一个按键才更新。
if (( ! $+functions[TRAPWINCH] )); then
  TRAPWINCH() {
    if zle && (( COLUMNS != _lu_columns )); then
      _lu_layout
      zle reset-prompt
    fi
  }
fi

setopt prompt_percent prompt_subst no_prompt_bang
PROMPT='${_lu_top}'$'\n''%F{#FB4934}${_lu_mark}%f '
RPROMPT=''
add-zsh-hook preexec _lu_preexec
add-zsh-hook precmd _lu_precmd
add-zle-hook-widget line-pre-redraw _lu_redraw
