#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${SCRIPT_DIR}"

if [[ "${1:-}" == -h || "${1:-}" == --help ]]; then
  echo "Usage: ./build.sh [output]"
  echo "Build for the current platform (WSL builds Windows); default: build/tui-bridge[.exe]"
  exit 0
fi
if [[ $# -gt 1 || "${1:-}" == -* ]]; then
  echo "Usage: ./build.sh [output]" >&2
  exit 1
fi
OUT_ARG="${1:-}"
VERSION="$(cat VERSION)"
if [[ ! "${VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Invalid VERSION: ${VERSION}" >&2
  exit 1
fi
VERSION_FLAG="-DTUI_BRIDGE_VERSION=\"${VERSION}\""

detect_target() {
  case "$(uname -s)" in
    Darwin)
      printf 'mac\n'
      ;;
    Linux)
      if command -v wslpath >/dev/null 2>&1; then
        printf 'win\n'
      else
        printf 'linux\n'
      fi
      ;;
    MINGW*|MSYS*|CYGWIN*)
      printf 'win\n'
      ;;
    *)
      printf 'unsupported\n'
      ;;
  esac
}

build_shared() {
  local out="$1"
  shift
  if [[ "${TUI_BRIDGE_MANAGED:-0}" != 1 ]]; then
    # Upstream libgit2 lacks the GitStatus index API. Use the pinned fork.
    source prompt/build.info
    local prefix="$SCRIPT_DIR/build/git-deps/$libgit2_version"
    if [[ ! -f "$prefix/lib/libgit2.a" ]]; then
      mkdir -p "$prefix/src"
      curl -fsSL "https://codeload.github.com/romkatv/libgit2/tar.gz/$libgit2_version" -o "$prefix/src.tar.gz"
      if command -v sha256sum >/dev/null; then
        echo "$libgit2_sha256  $prefix/src.tar.gz" | sha256sum -c -
      else
        echo "$libgit2_sha256  $prefix/src.tar.gz" | shasum -a 256 -c -
      fi
      tar xzf "$prefix/src.tar.gz" -C "$prefix/src" --strip-components=1
      cmake -S "$prefix/src" -B "$prefix/obj" -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DBUILD_CLAR=OFF -DBUILD_SHARED_LIBS=OFF \
        -DREGEX_BACKEND=builtin -DUSE_GSSAPI=OFF -DUSE_HTTPS=OFF -DUSE_HTTP_PARSER=builtin \
        -DUSE_NTLMCLIENT=OFF -DUSE_SSH=OFF -DZERO_NSEC=ON
      cmake --build "$prefix/obj" --parallel "${NIX_BUILD_CORES:-4}" --target git2
      mkdir -p "$prefix/lib"
      cp "$prefix/obj/libgit2.a" "$prefix/lib/"
    fi
    export CPPFLAGS="-I$prefix/src/include ${CPPFLAGS:-}"
    export LDFLAGS="-L$prefix/lib ${LDFLAGS:-}"
  fi
  make -f prompt/Makefile -j"${NIX_BUILD_CORES:-4}" TARGET="$TARGET" OUT="$out" SOURCES="$*" shared
}

build_linux() {
  local out="${1:-tui-bridge}"
  local gen_dir="${SCRIPT_DIR}/linux/gen"
  local wlr_xml="${SCRIPT_DIR}/linux/protocol/wlr-data-control-unstable-v1.xml"
  local ext_xml="${SCRIPT_DIR}/linux/protocol/ext-data-control-v1.xml"
  local sources=(
    "third_party/cjson/cJSON.c"
    "request-dispatch.c"
    "tui-bridge.c"
    "linux/im.c"
    "linux/clipboard-bridge.c"
    "linux/clipboard-x11.c"
    "linux/platform.c"
    "linux/gen/wlr-data-control-unstable-v1-protocol.c"
    "linux/gen/ext-data-control-v1-protocol.c"
  )
  mkdir -p "${gen_dir}"
  wayland-scanner client-header "${wlr_xml}" \
    "${gen_dir}/wlr-data-control-unstable-v1-client-protocol.h"
  wayland-scanner private-code "${wlr_xml}" \
    "${gen_dir}/wlr-data-control-unstable-v1-protocol.c"
  wayland-scanner client-header "${ext_xml}" \
    "${gen_dir}/ext-data-control-v1-client-protocol.h"
  wayland-scanner private-code "${ext_xml}" \
    "${gen_dir}/ext-data-control-v1-protocol.c"

  build_shared "$out" "${sources[@]}"
}

build_mac() {
  # GNU gcc may precede Apple clang on PATH and does not support ObjC ARC.
  if [[ "${TUI_BRIDGE_MANAGED:-0}" != 1 ]]; then
    export CC=clang CXX=clang++
  fi
  local out="${1:-tui-bridge}"
  local sources=(
    "third_party/cjson/cJSON.c"
    "request-dispatch.c"
    "tui-bridge.c"
    "mac/im.m"
    "mac/clipboard-bridge.m"
    "mac/platform.c"
  )
  build_shared "$out" "${sources[@]}"
}

build_win() {
  local out="${1:-tui-bridge}"
  local out_basename
  local out_dir
  local sources=(
    "third_party/cjson/cJSON.c"
    "request-dispatch.c"
    "tui-bridge.c"
    "win/im.c"
    "win/clipboard-bridge.c"
    "win/platform.c"
  )
  local cflags=("-O3" "-flto" "-DNDEBUG" "-s" "-static" "-Wl,--gc-sections")
  local ldflags=("-luser32" "-limm32" "-lole32" "-luuid" "-lmsctfmonitor")

  out_basename="$(basename "${out}")"
  out_dir="$(dirname "${out}")"
  mkdir -p "${out_dir}"

  local built
  if command -v wslpath >/dev/null 2>&1; then
    local win_build_dir_wsl
    local win_temp_root="${WIN_TEMP_ROOT:-$(cmd.exe /c echo %TEMP% | tr -d '\r')}"
    local src_args=()
    local src

    win_build_dir_wsl="$(mktemp -d "$(wslpath -u "${win_temp_root}")/tui-bridge.XXXXXX")"

    for src in "${sources[@]}"; do
      src_args+=("$(wslpath -w "${SCRIPT_DIR}/${src}")")
    done

    (
      cd "${win_build_dir_wsl}"
      "${WIN_CC:-gcc.exe}" "${src_args[@]}" -o "${out_basename}" "${VERSION_FLAG}" "${cflags[@]}" "${ldflags[@]}"
    )

    if [[ -f "${win_build_dir_wsl}/${out_basename}" ]]; then
      cp "${win_build_dir_wsl}/${out_basename}" "${out}"
    else
      cp "${win_build_dir_wsl}/${out_basename}.exe" "${out}"
    fi
    built="${out}"
    rm -rf "${win_build_dir_wsl}"
  else
    "${WIN_CC:-gcc}" "${sources[@]}" -o "${out}" "${VERSION_FLAG}" "${cflags[@]}" "${ldflags[@]}"
    built="${out}"
  fi

  if [[ ! -f "${built}" ]]; then
    echo "build_win: expected output '${built}' not found after build" >&2
    exit 1
  fi
}

TARGET="$(detect_target)"
if [[ -z "${OUT_ARG}" ]]; then
  OUT_ARG="build/tui-bridge"
  if [[ "${TARGET}" == win ]]; then
    OUT_ARG+=".exe"
  fi
fi
mkdir -p "$(dirname "${OUT_ARG}")"

case "${TARGET}" in
  mac)
    build_mac "${OUT_ARG}"
    ;;
  win)
    build_win "${OUT_ARG}"
    ;;
  linux)
    build_linux "${OUT_ARG}"
    ;;
  *)
    echo "Unsupported platform for auto build: ${TARGET}" >&2
    echo "Usage: ./build.sh [output]" >&2
    exit 1
    ;;
esac
