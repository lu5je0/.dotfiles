#!/usr/bin/env bash
# Run the extension and a real GTK client in a disposable Wayland session.
set -eu
tests=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
cleanup_test_home() {
    # GVfs may finish writing metadata after the private session exits.
    rm -rf -- "$work" 2>/dev/null && return 0
    sleep 0.3
    rm -rf -- "$work"
}
trap cleanup_test_home EXIT
unset DBUS_SESSION_BUS_ADDRESS DISPLAY WAYLAND_DISPLAY SESSION_MANAGER
export HOME="$work" XDG_RUNTIME_DIR="$work/runtime" XDG_DATA_HOME="$work/data"
export XDG_CONFIG_HOME="$work/config" XDG_STATE_HOME="$work/state" XDG_CACHE_HOME="$work/cache"
export XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=GNOME GSETTINGS_BACKEND=keyfile
export GTK_A11Y=none GSK_RENDERER=cairo DECORATION_TEST_ROOT="$work"
mkdir -m 700 "$XDG_RUNTIME_DIR"
config="$HOME/.dotfiles/gnome/window-decorations@lu5je0"
mkdir -p "$config"
echo '{"rules":[{"match":["*"],"radius":23}]}' > "$config/config.json"
gnome-extensions pack --out-dir="$work" --extra-source=effect.js --extra-source=config.js \
    --extra-source=rules.js --extra-source=config.json "$tests/.."
gnome-extensions install "$work/window-decorations@lu5je0.shell-extension.zip"
bundled="$XDG_DATA_HOME/gnome-shell/extensions/window-decorations@lu5je0/config.json"
cmp "$tests/../config.json" "$bundled"
echo '{"rules":[{"match":["*"],"radius":12}]}' > "$bundled"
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
for i in {1..350}; do
    if [ -e terminal ]; then
        mv terminal started
        kitty -c NONE -o linux_display_server=wayland -o native_titlebar_tabs=yes \
            -o remember_window_size=no -o initial_window_width=720 -o initial_window_height=420 \
            -o confirm_os_window_close=0 sleep 20 &
    fi
    if [ -e chrome ]; then
        mv chrome chrome-started
        google-chrome-stable --user-data-dir="$HOME/chrome-profile" --ozone-platform=wayland \
            --no-first-run --no-default-browser-check --disable-background-networking \
            --window-size=900,540 --disable-sync --disable-gpu --password-store=basic about:blank &
    fi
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
