# Git 和高亮共用 tui-bridge 的一个连接。帧以 RS 结束，字段以 US 分隔。
[[ -o interactive ]] || return 1
(( _tui_enabled )) && return 0
typeset -g _tui_socket=$HOME/.local/state/tui-bridge/socket
if [[ $OSTYPE == linux* && $XDG_RUNTIME_DIR == /* ]]; then
  _tui_socket=$XDG_RUNTIME_DIR/tui-bridge/socket
elif [[ $OSTYPE != (darwin*|linux*) ]]; then
  return 1
fi
zmodload zsh/system zsh/parameter zsh/net/socket zsh/zselect 2>/dev/null || return 1
typeset -g _tui_rx='' _tui_buffer=''
typeset -gi _tui_seq=0 _tui_busy=0
typeset -gi _tui_meta_hits=0 _tui_meta_misses=0
typeset -gA _tui_meta=() _tui_external=()
typeset -ga _tui_frames=()

_tui_connect() {
  emulate -L zsh
  local REPLY socket=$_tui_socket
  if ! { [[ -S $socket && -O $socket ]] && zsocket "$socket" 2>/dev/null }; then
    # 热路径只连套接字。首次连接或进程异常退出时才请求启动。
    local bridge=${commands[tui-bridge]:-$HOME/.local/bin/tui-bridge}
    [[ -x $bridge && -z $WSL_DISTRO_NAME ]] || return 1
    "$bridge" --ensure </dev/null >/dev/null 2>&1 || return 1
    [[ -S $socket && -O $socket ]] && zsocket "$socket" 2>/dev/null || return 1
  fi
  # 留出 3–9 给用户的重定向。zsocket 不支持 CLOEXEC，执行命令前主动关闭。
  exec {_tui_fd}>&$REPLY {REPLY}>&- || return 1
  zle -F $_tui_fd _tui_readable || { _tui_close; return 1; }
}

_tui_close() {
  [[ -n $_tui_fd ]] || return 0
  zle -F $_tui_fd
  exec {_tui_fd}>&-
  unset _tui_fd
  _prompt_pending=0 _tui_busy=0
  _tui_rx='' _tui_buffer=''
}

_tui_failed() {
  _tui_close
  _prompt_git=''
  if zle; then
    region_highlight=( "${(@)region_highlight:#* memo=tui-bridge}" )
    zle reset-prompt
  fi
}

# 按字节切分，接收端按 RS 组帧。长 G/H 帧使用同名局部数组。
_tui_split() {
  emulate -L zsh +o multibyte
  local -i offset
  _tui_frames=()
  for (( offset=1; offset <= $#1; offset+=4096 )); do
    _tui_frames+=( "${1[offset,offset+4095]}" )
  done
}

# 无参数时发送已校验并分块的 C/N 帧。
_tui_send() {
  emulate -L zsh -o localtraps +o multibyte
  [[ -n $_tui_fd ]] || return 1
  trap '' PIPE
  local -a reply
  local frame
  if (( $# )); then
    [[ $2 != *$'\x1e'* ]] || return 1
    frame=$1$'\x1f'$2$'\x1e'
    if (( $#frame <= 4096 )); then
      zselect -t 0 -w $_tui_fd && syswrite -o $_tui_fd -- "$frame" && return 0
      _tui_failed
      return 1
    fi
    local -a _tui_frames
    _tui_split "$frame"
  fi
  # 每次只写一小块。对端繁忙时丢弃整个连接，避免 ZLE 卡在写入半帧上。
  for frame in "${_tui_frames[@]}"; do
    zselect -t 0 -w $_tui_fd && syswrite -o $_tui_fd -- "$frame" || {
      _tui_failed
      return 1
    }
  done
}

# 只传别名的名称和用途。词法分割不会求值，别名里的参数、变量和管道内容留在本地。
_tui_alias_hints() {
  local name head kind body
  local -a parts
  local -i hops
  _tui_external=()
  for name in ${(k)aliases}; do
    head=$name kind=plain
    for (( hops=0; hops<8; ++hops )); do
      body=$aliases[$head]
      parts=( "${(@z)body}" )
      head=$parts[1]
      [[ -n $head && $head != $name && -n $aliases[$head] ]] || break
    done
    if [[ $parts[-1] == ('|'|'|&'|'&&'|'||'|';') ]]; then
      kind=next
    else
      case $head in
        sudo|doas|env|nice|exec|ionice|stdbuf|run0|command|builtin|noglob|nohup|setsid|pkexec)
          kind=$head
          ;;
        *)
          if [[ $head == [a-zA-Z_]* && $head != *[^a-zA-Z0-9_.-]* ]] &&
             (( ! ${+builtins[$head]} && ! ${+functions[$head]} )) &&
             [[ -z ${reswords[(r)$head]} ]]; then
            _tui_external[$head]=${+commands[$head]}
            (( _tui_external[$head] )) || kind=missing
          fi
          ;;
      esac
    fi
    words+=( $'\x1d'${kind}$'\x1d'${name} )
  done
}

# rehash 或 hash 也能改变别名指向的命令是否存在，只核对用到的命令。
_tui_commands_unchanged() {
  local cmd
  for cmd in ${(k)_tui_external}; do
    [[ ${+commands[$cmd]} == "$_tui_external[$cmd]" ]] || return 1
  done
  return 0
}

# 在提示符出现或延迟加载改变命令列表后同步 C、N。
_tui_sync() {
  local comments=${1:-$options[interactivecomments]} autocd=${2:-$options[autocd]}
  emulate -L zsh
  [[ -n $_tui_fd ]] || return 1
  _tui_buffer=''
  (( ++_tui_seq ))
  [[ $PWD != *$'\x1f'* ]] || return 1
  # 只在当前 shell 的非导出关联数组中比较定义。q 转义别名正文中的分隔符。
  local defs="${(pj:\0:)${(@kvq)aliases}}"
  # 直接拼接键名，命中时不再构造中间数组或另存一份完整函数名。
  if [[ $_tui_meta[aliases] == "$defs" && "${(kpj:\0:)functions}" == "$_tui_meta[functions]" &&
        "${(kpj:\0:)builtins}" == "$_tui_meta[builtins]" && "${(pj:\0:)reswords}" == "$_tui_meta[reserved]" &&
        $_tui_meta[path] == "$PATH" && $_tui_meta[comments] == "$comments" &&
        $_tui_meta[autocd] == "$autocd" ]] && _tui_commands_unchanged; then
    (( ++_tui_meta_hits ))
  else
    (( ++_tui_meta_misses ))
    local -a words=( "${(@k)builtins}" "${(@k)functions:#_*}" "${reswords[@]}" )
    [[ $comments == on ]] || words+=( $'\x1dno-comments' )
    [[ $autocd == on ]] || words+=( $'\x1dno-autocd' )
    _tui_alias_hints
    local names="${(pj:\x1f:)words}"
    [[ $names != *$'\x1e'* && $PATH != *$'\x1e'* ]] || { _tui_meta=(); return 1; }
    _tui_meta=( aliases "$defs" functions "${(kpj:\0:)functions}"
                builtins "${(kpj:\0:)builtins}" reserved "${(pj:\0:)reswords}"
                path "$PATH" comments "$comments" autocd "$autocd" frame "$names" )
  fi
  # 目录变化只需重新打包 C/N，不用重新分类别名。
  if [[ $_tui_meta[cwd] != "$PWD" ]]; then
    [[ $PWD != *$'\x1e'* ]] || return 1
    _tui_split $'C\x1f'"$PWD"$'\x1f'"$PATH"$'\x1eN\x1f'"$_tui_meta[frame]"$'\x1e'
    _tui_meta[cwd]=$PWD
  fi
  # 每次重连都是独立会话，不能因为本地命中而省略 N 帧。
  _tui_send
}

# Zinit 在 atload 返回后才移除当前任务。同一批插件只在最后同步一次。
_tui_loaded() {
  [[ -n $_tui_fd ]] && (( $#ZINIT_RUN <= 1 )) && zle || return 0
  zle _tui_refresh -f nolast
}

# 在 ZLE 小部件中读取当前输入，沿用提示符处的选项，避免读到插件的局部选项。
_tui_refresh() {
  _tui_sync "$_tui_meta[comments]" "$_tui_meta[autocd]" || { _tui_failed; return 0; }
  _tui_highlight
}

_tui_highlight() {
  [[ -n $_tui_fd && $_tui_buffer != "$BUFFER" ]] || return 0
  _tui_buffer=$BUFFER
  (( ++_tui_seq ))
  if [[ -z $BUFFER || $#BUFFER -gt 1024 || $BUFFER == *$'\x1e'* ]]; then
    region_highlight=( "${(@)region_highlight:#* memo=tui-bridge}" )
  elif (( ! _tui_busy )); then
    _tui_send H$_tui_seq "$BUFFER" && _tui_busy=$_tui_seq
  fi
  return 0
}

# 只保留一个在途请求。连续输入期间，中间状态直接丢弃。
_tui_apply() {
  [[ $1 == H$_tui_busy ]] || return 0
  _tui_busy=0
  if [[ $1 != H$_tui_seq || $BUFFER != "$_tui_buffer" ]]; then
    _tui_buffer=''
    _tui_highlight
    return
  fi
  shift
  region_highlight=( "${(@)region_highlight:#* memo=tui-bridge}" )
  [[ -z $1 ]] || region_highlight=( "${^@} memo=tui-bridge" "${region_highlight[@]}" )
  zle -R
}

# zle -F -w 会覆盖 LASTWIDGET，打断连续的 Ctrl+D 等按键。
_tui_readable() {
  zle _tui_receive -f nolast -- "$1"
}

_tui_receive() {
  emulate -L zsh
  [[ $1 == "$_tui_fd" ]] || return 0
  local part frame
  local -a fields
  sysread -t 0 -i $_tui_fd -s 16384 part || {
    (( $? == 4 )) || _tui_failed
    return 0
  }
  _tui_rx+=$part
  while [[ $_tui_rx == *$'\x1e'* ]]; do
    frame=${_tui_rx%%$'\x1e'*}
    # 按已知长度跳过帧和 RS，长行用最短前缀匹配会反复扫描。
    _tui_rx=${_tui_rx[$#frame+2,-1]}
    fields=( "${(@ps:\x1f:)frame}" )
    case $fields[1] in
      H<->) _tui_apply "${fields[@]}" ;;
      G<->) _tui_status "${fields[@]}" ;;
    esac
  done
}

# GitStatus 的原生响应顺序。只提取提示符需要的字段。
_tui_status() {
  [[ $1 == G$_prompt_pending ]] || return 0
  local VCS_STATUS_RESULT=none
  if [[ $2 == 1 && $# -ge 29 ]]; then
    VCS_STATUS_RESULT=ok-async
    local VCS_STATUS_WORKDIR=$3 VCS_STATUS_COMMIT=$4 VCS_STATUS_LOCAL_BRANCH=$5
    local VCS_STATUS_REMOTE_BRANCH=$6 VCS_STATUS_ACTION=$9 VCS_STATUS_NUM_STAGED=${11}
    local VCS_STATUS_NUM_UNSTAGED=${12} VCS_STATUS_NUM_CONFLICTED=${13} VCS_STATUS_NUM_UNTRACKED=${14}
    local VCS_STATUS_COMMITS_AHEAD=${15} VCS_STATUS_COMMITS_BEHIND=${16} VCS_STATUS_STASHES=${17}
    local VCS_STATUS_TAG=${18} VCS_STATUS_PUSH_COMMITS_AHEAD=${24} VCS_STATUS_PUSH_COMMITS_BEHIND=${25}
    local VCS_STATUS_COMMIT_SUMMARY=${29}
  fi
  _prompt_git_done
}

zle -N _tui_receive
_tui_connect || return 1
typeset -gi _tui_enabled=1
autoload -Uz add-zsh-hook add-zle-hook-widget
add-zsh-hook preexec _tui_close
add-zsh-hook zshexit _tui_close
add-zle-hook-widget line-pre-redraw _tui_highlight
if (( $+functions[@zinit-register-annex] )); then
  zle -N _tui_refresh
  @zinit-register-annex tui-bridge hook:atload-99 _tui_loaded
fi
# history-substring-search 会调用此入口。缺失时它会在每次输入后清空全部颜色。
_zsh_highlight() { _tui_highlight; }
