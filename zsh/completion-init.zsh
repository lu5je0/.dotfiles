_dotfiles_compinit_cleanup() {
  emulate -L zsh
  setopt noclobber
  local cache=$1 marker=$2 current=$3 file base
  local -a expired
  local -i ttl=$(( 30 * 24 * 60 * 60 ))

  # 并发打开多个窗口时，只有成功创建当天标记的进程负责清理。
  print -r -- "$$" > "$marker" || return 0
  # 正常缓存按每日审计的时间判断，缺少标记的残留文件按自身时间判断。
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

_dotfiles_compinit_cache() {
  emulate -L zsh
  local personal=$1 cache="${XDG_CACHE_HOME:-$HOME/.cache}/zsh/compinit"
  [[ -d $cache ]] || command mkdir -p -m 700 -- "$cache" 2>/dev/null || :
  # compinit 会执行缓存内容。目录不可用或权限不安全时只初始化内存中的映射。
  local -a safe=( "$cache"(N/Uf:g-w:f:o-w:) )
  if (( ! $#safe )) || [[ ! -w $cache ]]; then
    compinit -D
    return
  fi

  local -aU dirs=( ${^fpath}(N-/) )
  local layout="${(j: :)${(@q)dirs}}"
  local prefix="$cache/zcompdump-$ZSH_VERSION-$#dirs"
  local dump stamp saved key
  local -a times modes owners files fresh

  # 同一组有序目录共享缓存。用目录数缩小查找范围，命中时不启动外部命令。
  for stamp in "$prefix"-<->.stamp(N.Uf:g-w:f:o-w:); do
    if IFS= read -r saved < "$stamp" && [[ $saved == "$layout|"* ]]; then
      dump=${stamp%.stamp}
      break
    fi
  done
  if [[ -z $dump ]]; then
    # 校验和只用于命名，缓存有效性仍由完整标记判断。
    local -a checksum
    checksum=( $(command cksum <<< "$layout") )
    [[ $checksum[1] == <-> ]] && dump="$prefix-$checksum[1]"
    saved=''
  fi

  # 目录 ctime 覆盖增删、改名和目录权限变化。
  if zmodload -F zsh/stat b:zstat &&
     zstat -A times -F '%s.%N' +ctime -- "$dirs[@]" &&
     zstat -A modes +mode -- "${(@)dirs:h}" &&
     zstat -A owners +uid -- "${(@)dirs:h}"; then
    key="$layout|$times|$modes|$owners"
    # 原地编辑不会改变目录时间。个人补全只读首行，函数体改动无需重建。
    local file header
    for file in "$personal"/_*(N-.); do
      [[ $file == (*.zwc|*~) ]] && continue
      header=''
      IFS=$' \t' read -r header < "$file" || [[ -n $header ]] || continue
      case $header in
        '#compdef'*|'#autoload'*) key+="|${(q)file:t}=${(q)header}" ;;
      esac
    done
  fi
  [[ -n $dump ]] && files=( "$dump"{,.zwc,.stamp}(N.Uf:g-w:f:o-w:) )
  if [[ -z $key || -z $dump ]]; then
    compinit -D || return 1
  elif [[ $#files == 3 && -s $dump && -s $dump.zwc && $saved == "$key" ]]; then
    fresh=( "$dump.stamp"(Nmh-24) )
    if (( $#fresh )); then
      compinit -C -d "$dump" || return 1
    else
      # 每天完整审计一次，复用现有映射，避免重新解析全部补全定义。
      compinit -d "$dump" || return 1
      [[ -n $_comp_secure ]] || command touch -- "$dump.stamp"
    fi
  else
    # compinit 只比较文件数量和版本。换目录或等量改名也要强制重新生成。
    local tmp="$dump.$$.$RANDOM" mask=$(umask)
    {
      umask 077
      compinit -d "$tmp" || return 1
      typeset -g _comp_dumpfile="$dump"
      if [[ -s $tmp && -z $_comp_secure ]]; then
        # 先发布文本和字节码，最后替换标记。多窗口并发时不读取半写的文件。
        command mv -f -- "$tmp" "$dump" &&
          zcompile -R "$tmp.zwc" "$dump" &&
          command mv -f -- "$tmp.zwc" "$dump.zwc" &&
          print -r -- "$key" >| "$tmp" &&
          command mv -f -- "$tmp" "$dump.stamp"
      fi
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

_dotfiles_compinit() {
  emulate -L zsh
  # 本地补全优先，插件补充系统尚未提供的命令。
  local personal="$HOME/.dotfiles/zsh/completions"
  fpath=("$personal" "${(@)fpath:#$ZINIT[COMPLETIONS_DIR]}" "$ZINIT[COMPLETIONS_DIR]")
  autoload -Uz compinit
  _dotfiles_compinit_cache "$personal" || return 1

  zicdreplay
  autoload -Uz _nix-profile
  compdef _nix-profile nix
  if [[ $_comps[kitty] == _kitty ]]; then
    compdef -n _kitty kitten clone-in-kitty
  fi
}

# 等 zoxide 和 zsh-completions 就绪，再回放 Zinit 暂存的补全注册。
zinit ice depth=1 lucid wait='0' atload='_dotfiles_compinit'
zinit light zsh-users/zsh-completions
