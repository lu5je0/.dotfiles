#!/usr/bin/env bash
# Run the extension and a real GTK client in a disposable Wayland session.
set -eu
tests=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
unset DBUS_SESSION_BUS_ADDRESS DISPLAY WAYLAND_DISPLAY SESSION_MANAGER
export HOME="$work" XDG_RUNTIME_DIR="$work/runtime" XDG_DATA_HOME="$work/data"
export XDG_CONFIG_HOME="$work/config" XDG_STATE_HOME="$work/state" XDG_CACHE_HOME="$work/cache"
export XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=GNOME GSETTINGS_BACKEND=keyfile
export GTK_A11Y=none GSK_RENDERER=cairo DECORATION_TEST_ROOT="$work"
mkdir -m 700 "$XDG_RUNTIME_DIR"
mkdir -p "$HOME/.dotfiles/nix/nixos/pkgs/window-decorations"
gnome-extensions pack --out-dir="$work" --extra-source=effect.js --extra-source=config.js \
    --extra-source=rules.js "$tests/.."
gnome-extensions install "$work/window-decorations@lu5je0.shell-extension.zip"
driver="$XDG_DATA_HOME/gnome-shell/extensions/decoration-test@local"
mkdir -p "$driver"
cp "$tests/session.js" "$driver/extension.js"
echo '{"uuid":"decoration-test@local","name":"Test","description":"Isolated test","shell-version":["51"]}' > "$driver/metadata.json"

cd "$work"
if ! dbus-run-session -- bash -eu > session.log 2>&1 <<'SESSION'
gsettings set org.gnome.shell enabled-extensions "['window-decorations@lu5je0', 'decoration-test@local']"
gsettings set org.gnome.shell welcome-dialog-last-shown-version "'51.1'"
gnome-shell --headless --force-animations --virtual-monitor 1280x800 --no-x11 &
shell=$!
trap 'kill "$shell" 2>/dev/null || true; wait "$shell" || true' EXIT
export WAYLAND_DISPLAY=wayland-0
for i in {1..100}; do
    if [ -e ready ]; then break; fi
    sleep 0.1
done
test -e ready
gnome-text-editor --new-window &
for i in {1..220}; do
    if [ -e result ]; then grep -qx PASS result; exit; fi
    sleep 0.1
done
exit 1
SESSION
then
    tail -60 session.log
    exit 1
fi
if grep -E 'JS ERROR|GNOME Shell-CRITICAL|Gjs-CRITICAL|Clutter-CRITICAL|Cogl-CRITICAL' session.log; then
    exit 1
fi
grep 'Decoration test passed' session.log
