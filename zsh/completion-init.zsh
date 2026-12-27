_dotfiles_compinit_cleanup() {
  emulate -L zsh
  setopt noclobber
  local cache=$1 marker=$2 current=$3 file base
  local -a expired
  local -i ttl=$(( 30 * 24 * 60 * 60 ))

  # 并发打开多个窗口时，只有成功创建当天标记的进程负责清理。
  print -r -- "$$" > "$marker" || return 0
  # 正常缓存按最近使用的时间判断，缺少标记的残留文件按自身时间判断。
  for file in "$cache"/zcompdump-<->.<->(|.<->)-<->-<->(|.zwc|.stamp)(N.Ums+$ttl); do
    base=${file%(.zwc|.stamp)}
    [[ $base == "$current" ]] && continue
    if [[ $file == *.stamp ]]; then
      expired+=( "$base"{,.zwc,.stamp}(N.U) )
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
  local -i rebuild=0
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

    local tmp="$dump.$$.$RANDOM" mask=$(umask)
    local move=mv
    zmodload -F zsh/files b:zf_mv 2>/dev/null && move=zf_mv
    {
      umask 077
      if (( rebuild )); then
        compinit -C -d "$tmp" || return 1
        typeset -g _comp_dumpfile="$dump"
        [[ -s $tmp ]] &&
          "$move" -f -- "$tmp" "$dump" &&
          zcompile -R "$tmp.zwc" "$dump" &&
          "$move" -f -- "$tmp.zwc" "$dump.zwc" || return 1
      else
        compinit -C -d "$dump" || return 1
      fi
      print -rl -- "$key" "$records[@]" >| "$tmp" &&
        "$move" -f -- "$tmp" "$dump.stamp" || return 1
    } always {
      umask "$mask"
      [[ ! -e $tmp && ! -e $tmp.zwc ]] || command rm -f -- "$tmp" "$tmp.zwc"
    }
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

_dotfiles_compinit_daily() {
  (( EPOCHSECONDS - _dotfiles_compinit_checked >= 86400 )) || return 0
  emulate -L zsh
  _dotfiles_compinit_checked=$EPOCHSECONDS
  local REPLY
  _dotfiles_compinit_signature "$HOME/.dotfiles/zsh/completions"
  if [[ $REPLY == "$_dotfiles_compinit_headers" ]]; then
    _dotfiles_compinit_bodies
  else
    comprefresh
  fi
}

_dotfiles_compinit() {
  emulate -L zsh
  # 本地补全优先，插件补充系统尚未提供的命令。
  local personal="$HOME/.dotfiles/zsh/completions"
  if [[ $1 != force ]]; then
    fpath=("$personal" "${(@)fpath:#$ZINIT[COMPLETIONS_DIR]}" "$ZINIT[COMPLETIONS_DIR]")
  fi
  local REPLY
  _dotfiles_compinit_signature "$personal"
  local personal_sig=$REPLY
  autoload -Uz compinit
  _dotfiles_compinit_cache "$personal" "$1" "$personal_sig" || return 1
  typeset -g _dotfiles_compinit_headers=$personal_sig

  if zmodload zsh/datetime zsh/parameter && zmodload -F zsh/stat b:zstat; then
    typeset -gi _dotfiles_compinit_checked=$EPOCHSECONDS
    typeset -gA _dotfiles_compinit_times
    _dotfiles_compinit_bodies "$1"
    autoload -Uz add-zsh-hook
    add-zsh-hook precmd _dotfiles_compinit_daily
  fi

  zicdreplay
  autoload -Uz _nix-profile
  compdef _nix-profile nix
  if [[ $_comps[kitty] == _kitty ]]; then
    compdef -n _kitty kitten clone-in-kitty
  fi
}

# 手动刷新当前 fpath 的映射和个人补全函数，无需等到次日。
comprefresh() {
  emulate -L zsh
  _comps=() _services=() _patcomps=() _postpatcomps=() _compautos=()
  _dotfiles_compinit force
}

# 等 zoxide 和 zsh-completions 就绪，再回放 Zinit 暂存的补全注册。
zinit ice depth=1 lucid wait='0' atload='_dotfiles_compinit'
zinit light zsh-users/zsh-completions
