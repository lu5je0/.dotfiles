#!/usr/bin/env bash
# Run the packaged extension in a private Wayland compositor with GTK clients.
set -eu
tests=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
cleanup_test_home() {
    # GVfs can flush metadata just after the private D-Bus session exits.
    rm -rf -- "$work" 2>/dev/null && return 0
    sleep 0.3
    rm -rf -- "$work"
}
trap cleanup_test_home EXIT
unset DBUS_SESSION_BUS_ADDRESS DISPLAY WAYLAND_DISPLAY SESSION_MANAGER
export HOME="$work" XDG_RUNTIME_DIR="$work/runtime" XDG_DATA_HOME="$work/data"
export XDG_CONFIG_HOME="$work/config" XDG_STATE_HOME="$work/state" XDG_CACHE_HOME="$work/cache"
export XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=GNOME GSETTINGS_BACKEND=keyfile
export GTK_A11Y=none GSK_RENDERER=cairo STAGE_TEST_ROOT="$work"
mkdir -m 700 "$XDG_RUNTIME_DIR"
gnome-extensions pack --out-dir="$work" --extra-source=model.js --extra-source=preview.js \
    "$tests/.."
gnome-extensions install "$work/stage-manager@lu5je0.shell-extension.zip"
gnome-extensions pack --out-dir="$work" "$tests/../../tilewindow@lu5je0"
gnome-extensions install "$work/tilewindow@lu5je0.shell-extension.zip"
driver="$XDG_DATA_HOME/gnome-shell/extensions/stage-test@local"
mkdir -p "$driver"
cp "$tests/stage-manager-session.js" "$driver/extension.js"
echo '{"uuid":"stage-test@local","name":"Stage test","description":"Isolated test","shell-version":["51"]}' > "$driver/metadata.json"

cd "$work"
if ! dbus-run-session -- bash -eu > session.log 2>&1 <<'SESSION'
gsettings set org.gnome.desktop.interface enable-hot-corners false
gsettings set org.gnome.mutter center-new-windows true
gsettings set org.gnome.mutter edge-tiling true
gsettings set org.gnome.mutter dynamic-workspaces true
gsettings set org.gnome.shell.app-switcher current-workspace-only false
gsettings set org.gnome.desktop.wm.keybindings switch-windows "[]"
gsettings set org.gnome.desktop.wm.keybindings switch-applications "['<Super>Tab', '<Alt>Tab']"
gsettings set org.gnome.shell welcome-dialog-last-shown-version "'51.1'"
gsettings set org.gnome.shell enabled-extensions "['tilewindow@lu5je0', 'stage-manager@lu5je0', 'stage-test@local']"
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
gnome-calculator &
for i in {1..950}; do
    if [ -e third ]; then
        mv third launched
        kitty --config NONE sleep 20 &
    fi
    if [ -e more ]; then
        mv more started
        gnome-text-editor --new-window &
        sleep 0.2
        gnome-text-editor --new-window &
    fi
    if [ -e result ]; then grep -qx PASS result; exit; fi
    sleep 0.1
done
exit 1
SESSION
then
    tail -80 session.log
    exit 1
fi
if grep -Ei 'JS ERROR|GNOME Shell-CRITICAL|Gjs-CRITICAL|Clutter-CRITICAL|Cogl-CRITICAL|failed to (compile|link).*shader|shader.*compilation failed' session.log; then
    exit 1
fi
grep 'Stage test passed' session.log
