#!/usr/bin/env bash
set -eu
tests=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
cleanup_test_home() {
    rm -rf -- "$work" 2>/dev/null && return 0
    sleep 0.3
    rm -rf -- "$work"
}
trap cleanup_test_home EXIT
unset DBUS_SESSION_BUS_ADDRESS DISPLAY WAYLAND_DISPLAY SESSION_MANAGER
export HOME="$work" XDG_RUNTIME_DIR="$work/runtime" XDG_DATA_HOME="$work/data"
export XDG_CONFIG_HOME="$work/config" XDG_STATE_HOME="$work/state" XDG_CACHE_HOME="$work/cache"
export XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=GNOME GSETTINGS_BACKEND=keyfile
export GTK_A11Y=none GSK_RENDERER=cairo GLASS_TEST_HOME="$work"
mkdir -m 700 "$XDG_RUNTIME_DIR"
gnome-extensions pack --out-dir="$work" --extra-source=model.js --extra-source=glass.js \
    --extra-source=options.js --extra-source=badges.js --extra-source=trash.js "$tests/.."
gnome-extensions install "$work/glass-dock@lu5je0.shell-extension.zip"
gnome-extensions pack --out-dir="$work" --extra-source=model.js --extra-source=icons.js \
    --extra-source=settings.js --extra-source=watcher.js --extra-source=menu.js "$tests/../../tray-shelf@lu5je0"
gnome-extensions install "$work/tray-shelf@lu5je0.shell-extension.zip"
gnome-extensions pack --out-dir="$work" --extra-source=model.js --extra-source=preview.js \
    "$tests/../../stage-manager@lu5je0"
gnome-extensions install "$work/stage-manager@lu5je0.shell-extension.zip"
driver="$XDG_DATA_HOME/gnome-shell/extensions/glass-test@local"
mkdir -p "$driver" "$XDG_DATA_HOME/applications"
cp "$tests/glass-dock-session.js" "$driver/extension.js"
echo '{"uuid":"glass-test@local","name":"Glass test","description":"Isolated test","shell-version":["51"]}' > "$driver/metadata.json"
cat > "$work/start.js" <<'JS'
imports.gi.versions.Gtk = '4.0';
const {Gtk, GLib} = imports.gi;
GLib.set_prgname('org.example.Lens');
GLib.usleep(1740000);
const app = new Gtk.Application({application_id: 'org.example.Lens'});
app.connect('activate', () => {
    const title = app.get_windows().length ? 'Second Lens' : 'Glass Dock test';
    const w = new Gtk.ApplicationWindow({application: app, title,
        default_width: 420, default_height: 255});
    w.child = new Gtk.Entry({placeholder_text: 'Input test', valign: Gtk.Align.CENTER});
    w.present();
});
app.run([]);
JS
cat > "$work/clipboard.js" <<'JS'
// Keep the helper mapped long enough to check both extensions after focus moves.
imports.gi.versions.Gtk = '4.0';
const {Gtk, GLib} = imports.gi;
const id = 'io.github.bugaevc.wl-clipboard';
GLib.set_prgname(id);
const app = new Gtk.Application({application_id: id});
app.connect('activate', () => {
    const w = new Gtk.ApplicationWindow({application: app, decorated: false, resizable: false,
        default_width: 1, default_height: 1});
    w.present();
});
app.run([]);
JS
cat > "$XDG_DATA_HOME/applications/org.example.Lens.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Lens
Icon=applications-graphics
StartupNotify=true
Exec=gjs "$work/start.js"
Actions=extra;

[Desktop Action extra]
Name=Open another Lens
Exec=gjs "$work/start.js"
DESKTOP
cat > "$XDG_DATA_HOME/applications/wine-glass-test.desktop" <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=Wine tray test
Icon=applications-games
StartupWMClass=GlassTray.exe
Exec=false
DESKTOP
mkdir -p "$HOME/Downloads" "$XDG_CONFIG_HOME"
echo 'XDG_DOWNLOAD_DIR="$HOME/Downloads"' > "$XDG_CONFIG_HOME/user-dirs.dirs"
cd "$work"
if ! dbus-run-session -- bash -eu > session.log 2>&1 <<'SESSION'
touch "$XDG_DATA_HOME/gnome-shell/update-check-51"
gsettings set org.gnome.shell welcome-dialog-last-shown-version "'51.1'"
gsettings set org.gnome.desktop.interface enable-hot-corners false
gsettings set org.gnome.shell favorite-apps "['org.gnome.Nautilus.desktop','org.example.Lens.desktop','org.gnome.Calculator.desktop','wine-glass-test.desktop']"
gsettings set org.gnome.shell enabled-extensions "['tray-shelf@lu5je0','glass-dock@lu5je0','glass-test@local']"
gnome-shell --headless --force-animations --virtual-monitor "${GLASS_MONITOR:-1440x900@60}" --virtual-monitor 1120x720@60 --no-x11 &
shell=$!
trap 'kill "$shell" 2>/dev/null || true; wait "$shell" || true' EXIT
for i in {1..720}; do
    if [ -e result ]; then grep -qx PASS result; exit; fi
    kill -0 "$shell" || exit 1
    sleep 0.1
done
exit 1
SESSION
then
    tail -100 session.log
    exit 1
fi
if grep -Ei -A10 'JS ERROR|GNOME Shell-CRITICAL|Gjs-CRITICAL|Clutter-CRITICAL|Cogl-CRITICAL|failed to (compile|link).*shader|shader.*compilation failed' session.log; then
    exit 1
fi
grep 'Glass test passed' session.log
