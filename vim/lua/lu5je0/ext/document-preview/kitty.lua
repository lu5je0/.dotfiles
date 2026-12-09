local M = {}

local launch_preview = [=[
url=$1
target=$2
ssh_port=$3
jump=$4
mode=$5
fallback=$6
port=${url#http://127.0.0.1:}
port=${port%%/*}

directory=$(mktemp -d "${TMPDIR:-/tmp}/nvim-preview.XXXXXX") || exit 1
control=$directory/ssh
cleanup() {
  ssh -S "$control" -O exit -- "$target" >/dev/null 2>&1
  rm -f "$control"
  rmdir "$directory"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

set -- -fN -o ExitOnForwardFailure=yes -o ControlMaster=yes -S "$control" -p "$ssh_port" \
  -L "127.0.0.1:$port:127.0.0.1:$port"
if [ -n "$jump" ]; then
  set -- "$@" -J "$jump"
fi
ssh "$@" -- "$target" || exit 1

open_browser() {
  if command -v xdg-open >/dev/null 2>&1; then
    xdg-open "$url" || return 1
  elif command -v open >/dev/null 2>&1; then
    open "$url" || return 1
  else
    return 1
  fi
  while curl --noproxy '*' -fsS --max-time 3 -o /dev/null "$url" 2>/dev/null; do
    sleep 2
  done
}

if [ "$mode" = browser ]; then
  open_browser
elif [ "$fallback" = yes ]; then
  terminal-browser open "$url" --no-merge || open_browser
else
  terminal-browser open "$url" --no-merge
fi
]=]

function M.connection(jumps)
  local ssh = vim.env.SSH_CONNECTION
  if not ssh or vim.fn.has('ttyout') ~= 1 then
    return
  end
  local host, port = ssh:match('^%S+ %d+ (%S+) (%d+)$')
  local jump = jumps[host]
  if host and (vim.env.TERM == 'xterm-kitty' or vim.env.KITTY_WINDOW_ID or (vim.env.TMUX and jump)) then
    local account = vim.uv.os_get_passwd()
    if account then
      return { account.username .. '@' .. host, port, jump or '' }
    end
  end
end

function M.open(url, connection, mode, fallback)
  local port = assert(url:match('^http://127%.0%.0%.1:(%d+)/'))
  local args = { 'sh', '-c', launch_preview, 'document-preview', url }
  vim.list_extend(args, connection)
  args[#args + 1] = mode
  args[#args + 1] = fallback and 'yes' or 'no'
  local command = vim.json.encode {
    cmd = 'launch',
    version = { 0, 26, 0 },
    no_response = true,
    payload = {
      args = args,
      type = mode == 'browser' and 'background' or 'window',
      self = true,
      location = 'vsplit',
      keep_focus = true,
      window_title = 'Document Preview ' .. port,
      focus_existing = '@title',
    },
  }
  local escaped = '\27P@kitty-cmd' .. command .. '\27\\'
  if vim.env.TMUX then
    escaped = '\27Ptmux;' .. escaped:gsub('\27', '\27\27') .. '\27\\'
  end
  vim.api.nvim_ui_send(escaped)
end

return M
