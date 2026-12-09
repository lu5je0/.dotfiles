#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DOTFILES_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd)"
cd -- "${SCRIPT_DIR}/.."

report() {
  nvim --headless -u NONE -i NONE -n -l "${SCRIPT_DIR}/report.lua" "$1" "${DOTFILES_ROOT}" "${@:2}"
}

case "${1:-}" in
  --check-results) report check; exit ;;
  '') ;;
  *) printf 'Usage: %s [--check-results]\n' "$0" >&2; exit 2 ;;
esac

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

mkdir -p "${SCRIPT_DIR}/.results"
NVIM_TEST_OUTPUT="$(mktemp -d "${SCRIPT_DIR}/.results/run.XXXXXX")"
trap 'rm -rf -- "${NVIM_TEST_OUTPUT}"' EXIT
printf '%s\n' "${specs}" > "${NVIM_TEST_OUTPUT}/specs"
report start "${NVIM_TEST_OUTPUT}"

run_logged_spec() {
  local spec="$1" name="${1#"${SCRIPT_DIR}/"}"
  local log="${NVIM_TEST_OUTPUT}/${name}.log"
  local started="${SECONDS}" status=0
  mkdir -p "$(dirname "${log}")" || return
  NVIM_LOG_FILE="${NVIM_LOG_FILE:-${log}.nvim}" NVIM_TEST_SKIP_FILE="${log}.skips" \
    run_spec "${spec}" < /dev/null > "${log}" 2>&1 || status=$?
  printf '%s\t%s\t%s\n' "${status}" "$((SECONDS - started))" "${name}"
}
export SCRIPT_DIR DOTFILES_ROOT NVIM_TEST_OUTPUT
export -f run_spec run_logged_spec

while IFS= read -r spec; do
  printf '%s\0' "${spec}"
done <<< "${specs}" | xargs -0 -n 1 -P "${jobs}" bash -c 'run_logged_spec "$1"' bash | (
  while IFS=$'\t' read -r status elapsed name; do
    printf '%s\t%s\t%s\n' "${status}" "${elapsed}" "${name}" >> "${NVIM_TEST_OUTPUT}/outcomes"
    printf '\n\033[1;34m[%s]\033[0m (%ss)\n' "${name}" "${elapsed}"
    cat "${NVIM_TEST_OUTPUT}/${name}.log"
    if [[ "${status}" != 0 && ( "${status}" != 77 || ! -s "${NVIM_TEST_OUTPUT}/${name}.log.skips" ) ]]; then
      printf 'Failed: %s\n' "${name}" >&2
    fi
  done
)
trap - EXIT
printf '\nTotal: %ss\n' "${SECONDS}"
report finish "${NVIM_TEST_OUTPUT}" "${jobs}" "${SECONDS}"
