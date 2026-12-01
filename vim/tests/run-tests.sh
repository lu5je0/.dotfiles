#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DOTFILES_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd)"
cd -- "${SCRIPT_DIR}/.."

run_spec() {
  case "$1" in
    "${SCRIPT_DIR}/misc/cron-parser_spec.lua")
      DOTFILES_ROOT="${DOTFILES_ROOT}" TZ=UTC luajit "$1"
      ;;
    *)
      nvim --headless -u NONE -i NONE -n -l "$1"
      ;;
  esac
}

specs="$(find "${SCRIPT_DIR}" -type f -name '*_spec.lua' | LC_ALL=C sort)"
if [[ -z "${specs}" ]]; then
  printf 'No test files found in %s\n' "${SCRIPT_DIR}" >&2
  exit 1
fi

result=0
while IFS= read -r spec; do
  printf '\n\033[1;34m[%s]\033[0m\n' "${spec#"${SCRIPT_DIR}/"}"
  if ! run_spec "${spec}" < /dev/null; then
    printf 'Failed: %s\n' "${spec#"${SCRIPT_DIR}/"}" >&2
    result=1
  fi
done <<< "${specs}"
exit "${result}"
