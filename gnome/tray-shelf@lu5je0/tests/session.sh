#!/usr/bin/env bash
set -eu
tests=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
unset DBUS_SESSION_BUS_ADDRESS DISPLAY WAYLAND_DISPLAY SESSION_MANAGER
export HOME="$work" XDG_RUNTIME_DIR="$work/runtime" XDG_DATA_HOME="$work/data"
export XDG_CONFIG_HOME="$work/config" XDG_STATE_HOME="$work/state" XDG_CACHE_HOME="$work/cache"
export XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=GNOME GSETTINGS_BACKEND=keyfile
export GTK_A11Y=none TRAY_TEST_HOME="$work"
mkdir -m 700 "$XDG_RUNTIME_DIR"
gnome-extensions pack --out-dir="$work" --extra-source=model.js --extra-source=icons.js \
    --extra-source=watcher.js --extra-source=menu.js --extra-source=settings.js "$tests/.."
gnome-extensions install "$work/tray-shelf@lu5je0.shell-extension.zip"
driver="$XDG_DATA_HOME/gnome-shell/extensions/tray-test@local"
mkdir -p "$driver"
cp "$tests/session.js" "$driver/extension.js"
echo '{"uuid":"tray-test@local","name":"Tray test","description":"Isolated test","shell-version":["51"]}' > "$driver/metadata.json"
cd "$work"
if ! dbus-run-session -- bash -eu > session.log 2>&1 <<'SESSION'
touch "$XDG_DATA_HOME/gnome-shell/update-check-51"
gsettings set org.gnome.shell welcome-dialog-last-shown-version "'51.1'"
gsettings set org.gnome.shell enabled-extensions "['tray-shelf@lu5je0','tray-test@local']"
gnome-shell --headless --virtual-monitor 1280x800@60 --no-x11 &
shell=$!
trap 'kill "$shell" 2>/dev/null || true; wait "$shell" || true' EXIT
for i in {1..200}; do
    if [ -e result ]; then grep -qx PASS result; exit; fi
    kill -0 "$shell" || exit 1
    sleep 0.1
done
exit 1
SESSION
then
    tail -55 session.log
    exit 1
fi
if grep -Ei -A5 'JS ERROR|CRITICAL|theme parsing error' session.log; then
    exit 1
fi
grep 'Tray passed' session.log
