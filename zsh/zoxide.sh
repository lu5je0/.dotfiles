if command -v zoxide > /dev/null 2>&1; then
  unalias zi
  local _zoxide_cache="$HOME/.cache/zoxide-init-${ZSH_VERSION}.zsh"
  local _zoxide_bin="${commands[zoxide]}"
  if [[ ! -f $_zoxide_cache || $_zoxide_bin -nt $_zoxide_cache ]]; then
    mkdir -p "${_zoxide_cache:h}"
    zoxide init zsh >| "$_zoxide_cache"
  fi
  source "$_zoxide_cache"

  function z() {
    # 同名子目录也按 zoxide 排名跳转，显式路径和目录栈参数保留原行为。
    if [[ $# -eq 1 && $1 != (.|..|-|[-+]<->|*/*) && -d $1 ]]; then
      local target
      if target=$(command zoxide query --exclude "$(__zoxide_pwd)" -- "$1" 2>/dev/null); then
        set -- -- "$target"
      fi
    fi
    __zoxide_z "$@"
  }
fi
