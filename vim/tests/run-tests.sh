#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DOTFILES_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd)"
cd -- "${SCRIPT_DIR}/.."

if [[ $# -ne 0 ]]; then
  printf 'Usage: %s\n' "$0" >&2
  exit 2
fi

# Headless and embedded Neovim instances can auto-detect desktop clipboard tools.
unset WAYLAND_DISPLAY DISPLAY

run_spec() {
  case "$1" in
    "${SCRIPT_DIR}/ext/cron-parser_spec.lua")
      DOTFILES_ROOT="${DOTFILES_ROOT}" TZ=UTC luajit "$1"
      ;;
    *)
      nvim --headless -u NONE -i NONE -n -l "$1"
      ;;
  esac
}

specs="$(find "${SCRIPT_DIR}" -path "${SCRIPT_DIR}/.results" -prune -o -type f -name '*_spec.lua' -print | LC_ALL=C sort)"
if [[ -z "${specs}" ]]; then
  printf 'No test files found in %s\n' "${SCRIPT_DIR}" >&2
  exit 1
fi

jobs="${NVIM_TEST_JOBS:-4}"
if [[ ! "${jobs}" =~ ^[1-9][0-9]*$ ]]; then
  printf 'NVIM_TEST_JOBS must be a positive integer\n' >&2
  exit 1
fi

NVIM_TEST_OUTPUT="$(mktemp -d "${TMPDIR:-/tmp}/nvim-tests.XXXXXX")"
trap 'rm -rf -- "${NVIM_TEST_OUTPUT}"' EXIT

run_logged_spec() {
  local spec="$1" name="${1#"${SCRIPT_DIR}/"}"
  local log="${NVIM_TEST_OUTPUT}/${name}.log"
  local started="${SECONDS}" status=0
  mkdir -p "$(dirname "${log}")" || return
  NVIM_LOG_FILE="${NVIM_LOG_FILE:-${log}.nvim}" NVIM_TEST_SUITE=1 \
    run_spec "${spec}" < /dev/null > "${log}" 2>&1 || status=$?
  printf '%s\t%s\t%s\n' "${status}" "$((SECONDS - started))" "${name}"
}
export SCRIPT_DIR DOTFILES_ROOT NVIM_TEST_OUTPUT
export -f run_spec run_logged_spec

while IFS= read -r spec; do
  printf '%s\0' "${spec}"
done <<< "${specs}" | xargs -0 -n 1 -P "${jobs}" bash -c 'run_logged_spec "$1"' bash | (
  passed=0 failed=0 skipped=0
  summary=()
  while IFS=$'\t' read -r status elapsed name; do
    printf '\n[%s]\n' "${name}"
    cat "${NVIM_TEST_OUTPUT}/${name}.log"
    detail=''
    case "${status}" in
      0) label=PASS; ((passed += 1)) ;;
      77) label=SKIP; ((skipped += 1)) ;;
      *) label=FAIL; ((failed += 1)); detail=" (exit ${status})" ;;
    esac
    summary+=("$(printf '%-4s  %3ss  %s%s' "${label}" "${elapsed}" "${name}" "${detail}")")
  done
  printf '\nTest summary\n'
  printf '%s\n' "${summary[@]}" | LC_ALL=C sort -k3
  printf '\n%d specs in %ss: %d passed, %d failed, %d skipped\n' "$((passed + failed + skipped))" "${SECONDS}" "${passed}" "${failed}" "${skipped}"
  [[ "${failed}" == 0 ]]
)
