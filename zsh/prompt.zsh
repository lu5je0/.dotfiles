# 双行提示符。Git 状态和语法高亮支持异步更新。
[[ -o interactive ]] || return 0
autoload -Uz add-zsh-hook add-zle-hook-widget
zmodload zsh/datetime || return 1

typeset -g _prompt_git='' _prompt_git_dir='' _prompt_top='' _prompt_mark='>'
typeset -gi _prompt_generation=0 _prompt_pending=0
typeset -gF _prompt_started=0
typeset -g _prompt_info='' _prompt_clock=''

_prompt_format_git() {
  emulate -L zsh
  _prompt_git=''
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
  _prompt_git="$out%f "
}

# 同一时间最多查询一次。快速切换目录时，旧结果不能覆盖新提示符。
_prompt_git_query() {
  (( _prompt_pending )) && return 0
  _prompt_pending=$_prompt_generation
  if [[ $PWD == *$'\x1f'* ]] || ! _tui_send G$_prompt_pending "$PWD"; then
    _prompt_pending=0
    _prompt_git=''
  fi
}

_prompt_git_done() {
  emulate -L zsh
  local request=$_prompt_pending before=$_prompt_git
  _prompt_pending=0
  if (( request != _prompt_generation )); then
    _prompt_git_query
    return 0
  fi
  [[ $_prompt_git_dir == "$PWD" ]] || return 0
  _prompt_format_git
  if [[ $_prompt_git != "$before" ]] && zle; then
    zle reset-prompt
  fi
}

# 计算可见列数，忽略颜色控制符，保留中文等宽字符的实际宽度。
_prompt_width() {
  emulate -L zsh -o extendedglob
  local text=${(%)1}
  text=${text//$'\e'\[[0-9\;]##m/}
  REPLY=${(m)#text}
}

_prompt_layout() {
  emulate -L zsh
  local prefix='%F{#83A598}# %F{#689D6A}%n %F{#A89984}@ %F{#98971A}%m%f '
  local right="$_prompt_info$_prompt_git%F{#A89984}$_prompt_clock%f" left REPLY
  local -i cols=$(( COLUMNS > 1 ? COLUMNS-1 : 1 )) room gap
  _prompt_width "$prefix"
  room=$(( cols-REPLY ))
  if (( room < 12 )); then
    prefix=''
    room=$cols
  fi
  _prompt_width "$right"
  if (( room < REPLY+14 )); then
    right=${_prompt_git% }
    _prompt_width "$right"
  fi
  if [[ -n $right ]] && (( room >= REPLY+14 )); then
    (( room -= REPLY+2 ))
  else
    right=''
  fi
  (( room > 80 )) && room=80
  left="$prefix%F{#FABD2F}%${room}<..<%~%<<%f"
  _prompt_top=$left
  (( _prompt_generation > 1 )) && _prompt_top=$'\n'$_prompt_top
  if [[ -n $right ]]; then
    _prompt_width "$left $right "
    gap=$(( cols-REPLY ))
    (( gap >= 0 )) && _prompt_top+=" %240F${(pl:$gap::.:)""}%f $right"
  fi
  return 0
}

_prompt_preexec() {
  _prompt_started=$EPOCHREALTIME
  # pico ssh already installs a preexec hook in its remote Zsh.
  if [[ $TERM == xterm-pico && -z $functions[_pico_ssh_command] ]]; then
    builtin print -rn -- $'\e]2;'"${(V)1}"$'\a'
    local prefix=${SSH_TTY:+remote-}
    local -a words
    words=( ${(z)1} )
    while [[ $words[1] == (command|exec|env|[a-zA-Z_]*=*) ]]; do shift words; done
    if [[ ${words[1]:t} == codex ]]; then
      builtin printf '\033]7501;state=idle:app=%scodex\007' "$prefix"
    else
      builtin printf '\033]7501;state=clear\007'
    fi
  fi
}

_prompt_precmd() {
  local rc=$? pipeline="${(j:|:)pipestatus}"
  local comments=$options[interactivecomments] autocd=$options[autocd]
  emulate -L zsh
  local -F elapsed=$(( EPOCHREALTIME-_prompt_started ))
  local duration env_name
  _prompt_clock=${(%):-%*}
  _prompt_mark='>'
  _prompt_info=''
  if [[ $pipeline == *'|'* && $pipeline == *[1-9]* ]]; then
    (( rc )) && _prompt_info="%160Ferr $pipeline%f " || _prompt_info="%70Fok $pipeline%f "
  elif (( rc > 128 && rc < 128 + $#signals )); then
    _prompt_info="%160F${signals[rc-127]}%f "
  fi
  if (( _prompt_started && elapsed >= 0.001 )); then
    if (( elapsed >= 1 )); then
      printf -v duration '%.1fs' "$elapsed"
    else
      printf -v duration '%.1fms' $(( elapsed*1000 ))
    fi
    _prompt_info+="%101F$duration%f "
  fi
  _prompt_started=0
  (( ${#jobstates} )) && _prompt_info+='%70F%%%f '
  [[ -n $DIRENV_DIR ]] && _prompt_info+='%178Fdirenv%f '
  env_name=${VIRTUAL_ENV:t}
  [[ -n $env_name ]] || env_name=${CONDA_DEFAULT_ENV:t}
  if [[ -n $env_name ]]; then
    env_name=${(V)env_name}
    _prompt_info+="%37F${env_name//\%/%%}%f "
  fi
  if [[ -n $IN_NIX_SHELL && $IN_NIX_SHELL != 0 ]]; then
    _prompt_info+="%74Fnix ${IN_NIX_SHELL//\%/%%}%f "
  fi
  [[ -n $http_proxy$https_proxy$all_proxy$HTTP_PROXY$HTTPS_PROXY$ALL_PROXY ]] &&
    _prompt_info+='%F{#689D6A}proxy%f '

  (( ++_prompt_generation ))
  (( _tui_enabled )) || return 0
  [[ $_prompt_git_dir == "$PWD" ]] || _prompt_git=''
  _prompt_git_dir=$PWD
  (( _tui_busy )) && _tui_close
  if [[ -z $_tui_fd ]] && ! _tui_connect; then
    _prompt_git=''
    return 0
  fi
  # Git 只需要工作目录。先启动扫描，让高亮元数据同步和扫描并行。
  _prompt_git_query
  if ! _tui_sync "$comments" "$autocd"; then
    _tui_close
    _prompt_git=''
  fi
}

# Kitty 会把自己的 precmd 移到最后。等到 ZLE 接管输入后再恢复主机名。
_prompt_title() {
  if [[ $TERM == xterm-pico && -z $functions[_pico_ssh_command] ]]; then
    builtin printf '\033]7501;state=idle:app=%szsh\007' "${SSH_TTY:+remote-}"
  fi
  [[ $TERM == dumb ]] || print -rn -- $'\e]0;'"${(V)HOST}"$'\a'
}

# 重绘时只检查编辑模式，不解析输入的命令，也不访问文件系统。
_prompt_redraw() {
  local mark='>'
  if [[ $KEYMAP == vicmd || $KEYMAP == visual ]]; then
    mark='<'
    (( REGION_ACTIVE )) && mark=V
  elif [[ $ZLE_STATE == *overwrite* ]]; then
    mark='^'
  fi
  [[ $_prompt_mark == "$mark" ]] && return 0
  _prompt_mark=$mark
  zle reset-prompt
}

# 在 Zsh 首次展开提示符时就按新宽度布局。等到 TRAPWINCH 再修正会先折行滚屏。
functions -M _prompt_layout 0 0
setopt prompt_percent prompt_subst no_prompt_bang
PROMPT='${$((_prompt_layout()))+}${_prompt_top}'$'\n''%F{#FB4934}${_prompt_mark}%f '
RPROMPT=''
add-zsh-hook preexec _prompt_preexec
add-zsh-hook precmd _prompt_precmd
add-zle-hook-widget line-init _prompt_title
add-zle-hook-widget line-pre-redraw _prompt_redraw
