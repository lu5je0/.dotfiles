#!@bash@

# nh 的图标库 rom 按终端名称识别 Nerd Fonts，未列入自带该字体的 Pico。
# 仅为 nh 默认启用，避免等待、计时符号显示成彩色 emoji。可用 NERD_FONTS=0 关闭。
export NERD_FONTS="${NERD_FONTS:-1}"

# 仅为本次重建追加缓存；保留原有 NIX_CONFIG 和所有 nh 参数。
cache_curl="@curl@"
if [[ -n "$cache_curl" && ${1-} == os && ( ${2-} == build || ${2-} == switch ) ]]; then
  if cache_info=$("$cache_curl" -fsS --max-time 2 \
    http://192.168.1.100:17500/nix-cache-info 2>/dev/null) \
    && [[ "$cache_info" == *"StoreDir: /nix/store"* ]]; then
    export NIX_CONFIG="${NIX_CONFIG-}"$'\n'"extra-substituters = http://192.168.1.100:17500?priority=30"
    echo 'nh: 使用 huskar 局域网缓存' >&2
  else
    echo 'nh: huskar 缓存不可用，使用原有缓存' >&2
  fi
fi

exec "@nh@" "$@"
