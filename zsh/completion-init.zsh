_dotfiles_compinit_cleanup() {
  emulate -L zsh
  setopt noclobber
  local cache=$1 marker=$2 current=$3 file base
  local -a expired
  local -i ttl=$(( 30 * 24 * 60 * 60 ))

  # 并发打开多个窗口时，只有成功创建当天标记的进程负责清理。
  print -r -- "$$" > "$marker" || return 0
  # 正常缓存按最近使用的时间判断，缺少标记的残留文件按自身时间判断。
  for file in "$cache"/zcompdump-<->.<->(|.<->)-<->-<->(|.zwc|.stamp|.lock)(N.Ums+$ttl); do
    base=${file%(.zwc|.stamp|.lock)}
    [[ $base == "$current" ]] && continue
    if [[ $file == *.stamp ]]; then
      expired+=( "$base"{,.zwc,.stamp,.lock}(N.U) )
    elif [[ ! -e $base.stamp && ! -L $base.stamp ]]; then
      expired+=( "$file" )
    fi
  done
  expired+=( "$cache"/.cleanup-<->(N.Ums+86400) )
  if (( $#expired )); then
    command rm -f -- "$expired[@]"
  fi
}

# compinit 按文件名决定优先级，只用首行声明注册映射。
_dotfiles_compinit_signature() {
  local file header
  local -a entries
  for file in "$1"/_*(N-.); do
    [[ $file == (*.zwc|*~|*[\;\|\&]*) ]] && continue
    header=''
    IFS=$' \t' read -r header < "$file" || :
    [[ $header == ('#compdef'|'#autoload')* ]] || header=''
    entries+=( "${(q)file:t}=${(q)header}" )
  done
  REPLY="${(j: :)entries}"
}

_dotfiles_compinit_records() {
  # Nix 的系统路径和 store 路径可能指向同一目录，只扫描一次。
  local -A signatures
  local -i i
  local dir
  signatures[${personal:A}]=$personal_sig
  for (( i=1; i <= $#dirs; ++i )); do
    if [[ $dirs[i] != "$personal" && $previous[i] == "$times[i]|"* ]]; then
      records+=( "$previous[i]" )
      continue
    fi
    dir=${dirs[i]:A}
    if (( ! ${+signatures[$dir]} )); then
      _dotfiles_compinit_signature "$dir"
      signatures[$dir]=$REPLY
    fi
    records+=( "$times[i]|$signatures[$dir]" )
    [[ ${previous[i]#*|} == "$signatures[$dir]" ]] || rebuild=1
  done
  return 0
}

# 缓存未命中时沿用调用方的 dump、key 和 records。锁只在生成文件时持有。
_dotfiles_compinit_publish() {
  emulate -L zsh
  local tmp="$dump.$$.$RANDOM" lock mask=$(umask) move=mv line target
  zmodload -F zsh/files b:zf_mv 2>/dev/null && move=zf_mv
  {
    umask 077
    if (( rebuild )); then
      if (( lockable )); then
        [[ ! -L $dump.lock ]] || return 1
        : >> "$dump.lock" || return 1
        if [[ $1 == async ]]; then
          zsystem flock -t 0 -f lock "$dump.lock" || return 0
        else
          zsystem flock -t 15 -f lock "$dump.lock" || return 1
        fi
        # 拿到锁前其他窗口可能已发布。手动刷新仍必须重建。
        local -a published=( "$dump"{,.zwc,.stamp}(N.Uf:g-w:f:o-w:) )
        if [[ $1 != force && $#published == 3 && -s $dump && -s $dump.zwc ]] &&
           IFS= read -r line < "$dump.stamp"; then
          if [[ $1 == async ]]; then
            [[ $line == "$saved" && $line != "$key" ]] || return 0
          elif [[ $line == "$key" ]]; then
            compinit -C -d "$dump"
            return
          fi
        fi
      fi

      # 首次构建在拿锁后才扫描补全目录，避免前台等待和重复扫描。
      (( $#records )) || _dotfiles_compinit_records
      # 编译文件内的脚本名必须与最终文件同名，故在私有子目录中预先编译。
      command mkdir -- "$tmp" || return 1
      target="$tmp/${dump:t}"
      compinit -C -d "$target" || return 1
      typeset -g _comp_dumpfile="$dump"
      [[ -s $target ]] && zcompile -R "$target.zwc" "$target" || return 1
      "$move" -f -- "$target" "$dump" &&
        "$move" -f -- "$target.zwc" "$dump.zwc" || return 1
    else
      compinit -C -d "$dump" || return 1
    fi
    # 标记最后发布，其他窗口看到新标记时两个文件都已就绪。
    print -rl -- "$key" "$records[@]" > "$tmp.stamp" &&
      "$move" -f -- "$tmp.stamp" "$dump.stamp" || return 1
  } always {
    umask "$mask"
    [[ -z $lock ]] || zsystem flock -u "$lock"
    [[ ! -e $tmp.stamp ]] || command rm -f -- "$tmp.stamp"
    if [[ -n $target && -d $tmp ]]; then
      command rm -f -- "$target" "$target.zwc"
      command rmdir -- "$tmp"
    fi
  }
}

# 只在等待重建的窗口注册。到下一个提示符再切换，避免重绑正在编辑的按键。
_dotfiles_compinit_adopt() {
  emulate -L zsh
  local dump=$_dotfiles_compinit_pending line
  local -a files=( "$dump"{,.zwc,.stamp}(N.Uf:g-w:f:o-w:) )
  local -i ready=0
  if [[ $1 != cancel && $FPATH == "$_dotfiles_compinit_fpath" ]]; then
    if [[ $#files == 3 && -s $dump && -s $dump.zwc ]] &&
       IFS= read -r line < "$dump.stamp" && [[ $line == "$_dotfiles_compinit_expected" ]]; then
      ready=1
    elif (( EPOCHSECONDS < _dotfiles_compinit_deadline )); then
      return 0
    fi
  fi
  add-zsh-hook -d precmd _dotfiles_compinit_adopt
  unset _dotfiles_compinit_pending _dotfiles_compinit_expected _dotfiles_compinit_fpath _dotfiles_compinit_deadline
  if (( ready )); then
    compinit -C -d "$dump" && _dotfiles_compinit_replay
  fi
}

_dotfiles_compinit_cache() {
  emulate -L zsh
  local personal=$1 personal_sig=$3 cache="${XDG_CACHE_HOME:-$HOME/.cache}/zsh/compinit"
  [[ -d $cache ]] || command mkdir -p -m 700 -- "$cache" 2>/dev/null || :
  # 信任 fpath，跳过 compaudit。可执行的缓存仍须属于本人，且不可由组或其他人写入。
  local -a safe=( "$cache"(N/Uf:g-w:f:o-w:) )
  local -aU dirs=( ${^fpath}(N-/) )
  local -a times
  # -C 跳过审计，-d /dev/null -D 禁止回退到读写 ~/.zcompdump。
  if (( ! $#safe )) || [[ ! -w $cache ]] ||
     ! zmodload -F zsh/stat b:zstat ||
     ! zstat -A times -F '%s.%N' +ctime -- "$dirs[@]"; then
    compinit -C -d /dev/null -D
    return
  fi

  local layout="${(j: :)${(@q)dirs}}"
  local prefix="$cache/zcompdump-$ZSH_VERSION-$#dirs"
  local dump stamp saved key REPLY
  local -a files fresh records
  local -i rebuild=0 reusable=0
  for stamp in "$prefix"-<->.stamp(N.Uf:g-w:f:o-w:); do
    if IFS= read -r saved < "$stamp" && [[ $saved == "$layout|"* ]]; then
      dump=${stamp%.stamp}
      break
    fi
  done
  if [[ -z $dump ]]; then
    local -a checksum
    checksum=( $(command cksum <<< "$layout") )
    if [[ $checksum[1] != <-> ]]; then
      compinit -C -d /dev/null -D
      return
    fi
    dump="$prefix-$checksum[1]"
    saved=''
  fi

  # 首行记录目录顺序和时间。个人补全额外检查首行声明以识别原地编辑。
  key="$layout|v2|$times|$personal_sig"
  files=( "$dump"{,.zwc,.stamp}(N.Uf:g-w:f:o-w:) )
  if [[ $2 == force || $#files != 3 || ! -s $dump || ! -s $dump.zwc ||
        $saved != "$layout|v2|"* ]]; then
    rebuild=1
  else
    reusable=1
  fi
  if (( ! rebuild )) && [[ $saved == "$key" ]]; then
    compinit -C -d "$dump" || return 1
    # 每天只更新一次最近使用时间，供后台过期清理。
    fresh=( "$dump.stamp"(Nmh-24) )
    (( $#fresh )) || command touch -- "$dump.stamp"
  else
    # 目录时间变化时只复查变动目录。SSH 原样替换文件时仅更新标记。
    local -a previous
    if (( ! rebuild )); then
      previous=( "${(@f)$(<"$dump.stamp")}" )
      if (( $#previous == $#dirs + 1 )) && [[ $previous[1] == "$saved" ]]; then
        shift previous
      else
        previous=()
        rebuild=1
      fi
    fi

    (( rebuild )) || _dotfiles_compinit_records

    local -i lockable=0
    if (( rebuild )) && zmodload -F zsh/system b:zsystem && zsystem supports flock; then
      lockable=1
    fi
    if (( lockable )) && [[ -o interactive && $2 != force ]] && zmodload zsh/datetime; then
      # 只复用同一版本和有序 fpath 的缓存。子进程不能把旧映射带入新 dump。
      unsetopt monitor
      (
        _comps=() _services=() _patcomps=() _postpatcomps=() _compautos=()
        _dotfiles_compinit_publish async
      ) </dev/null &>/dev/null &!
      if (( reusable )); then
        compinit -C -d "$dump" || return 1
      else
        # 首次启动先保留 Zsh 内建补全，等 compinit 就绪再回放插件注册。
        deferred=1
      fi
      typeset -g _dotfiles_compinit_pending=$dump _dotfiles_compinit_expected=$key
      typeset -g _dotfiles_compinit_fpath=$FPATH
      typeset -gi _dotfiles_compinit_deadline=$(( EPOCHSECONDS + 30 ))
      autoload -Uz add-zsh-hook
      add-zsh-hook precmd _dotfiles_compinit_adopt
    else
      _dotfiles_compinit_publish "$2" || return 1
    fi
  fi

  local day
  if zmodload -F zsh/datetime b:strftime && strftime -s day %Y%m%d &&
     [[ ! -e "$cache/.cleanup-$day" ]]; then
    unsetopt monitor
    _dotfiles_compinit_cleanup "$cache" "$cache/.cleanup-$day" "$dump" </dev/null &>/dev/null &!
  fi
}

# 仅重置本终端从个人目录加载的函数，下一次补全时才执行新代码。
_dotfiles_compinit_bodies() {
  emulate -L zsh
  local dir="$HOME/.dotfiles/zsh/completions" file name
  local -a files=( "$dir"/_*(N-.) ) stats
  files=( "${(@)files:#(*.zwc|*~|*[\;\|\&]*)}" )
  if (( $#files )); then
    zstat -n -A stats -F '%s.%N' +ctime -- "$files[@]" || return 1
  fi
  local -A current=( "$stats[@]" )
  for file in "${(@k)_dotfiles_compinit_times}"; do
    [[ $1 != force && $current[$file] == "$_dotfiles_compinit_times[$file]" ]] && continue
    name=${file:t}
    [[ $functions_source[$name] == "$file" ]] || continue
    unfunction -- "$name"
    [[ -n $current[$file] ]] && autoload -Uz -- "$name"
  done
  typeset -gA _dotfiles_compinit_times=( "$stats[@]" )
}

_dotfiles_compinit_hourly() {
  (( EPOCHSECONDS - _dotfiles_compinit_checked >= 3600 )) || return 0
  emulate -L zsh
  _dotfiles_compinit_checked=$EPOCHSECONDS
  local REPLY
  _dotfiles_compinit_signature "$HOME/.dotfiles/zsh/completions"
  if [[ $REPLY == "$_dotfiles_compinit_headers" ]]; then
    _dotfiles_compinit_bodies
  else
    _dotfiles_compinit hourly
  fi
}

_dotfiles_compinit() {
  emulate -L zsh
  # 本地补全优先，插件补充系统尚未提供的命令。
  local personal="$HOME/.dotfiles/zsh/completions"
  if [[ $1 == (force|hourly) ]]; then
    [[ -z $_dotfiles_compinit_pending ]] || _dotfiles_compinit_adopt cancel
    _comps=() _services=() _patcomps=() _postpatcomps=() _compautos=()
  else
    fpath=("$personal" "${(@)fpath:#$ZINIT[COMPLETIONS_DIR]}" "$ZINIT[COMPLETIONS_DIR]")
  fi
  local REPLY
  _dotfiles_compinit_signature "$personal"
  local -i deferred=0
  local personal_sig=$REPLY
  autoload -Uz compinit
  _dotfiles_compinit_cache "$personal" "$1" "$personal_sig" || return 1
  typeset -g _dotfiles_compinit_headers=$personal_sig

  if zmodload zsh/datetime zsh/parameter && zmodload -F zsh/stat b:zstat; then
    typeset -gi _dotfiles_compinit_checked=$EPOCHSECONDS
    typeset -gA _dotfiles_compinit_times
    _dotfiles_compinit_bodies "$1"
    autoload -Uz add-zsh-hook
    add-zsh-hook precmd _dotfiles_compinit_hourly
  fi

  (( deferred )) || _dotfiles_compinit_replay
}

_dotfiles_compinit_replay() {
  zicdreplay
  autoload -Uz _nix-profile
  compdef _nix-profile nix
  if [[ $_comps[kitty] == _kitty ]]; then
    compdef -n _kitty kitten clone-in-kitty
  fi
}

# 手动刷新当前 fpath 的映射和个人补全函数，无需等到下次检查。
comprefresh() {
  _dotfiles_compinit force
}

# 等 zoxide 和 zsh-completions 就绪，再回放 Zinit 暂存的补全注册。
zinit ice depth=1 lucid wait='0' atload='_dotfiles_compinit'
zinit light zsh-users/zsh-completions
