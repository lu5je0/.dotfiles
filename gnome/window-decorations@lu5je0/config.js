import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Shell from 'gi://Shell';
import {parseRules} from './rules.js';

export function getWindowIdentifiers(win) {
    const app = Shell.WindowTracker.get_default().get_window_app(win);
    return [...new Set([win.get_wm_class_instance(), win.get_wm_class(),
        win.get_gtk_application_id(), win.get_sandboxed_app_id?.(), app?.get_id(), app?.get_name()]
        .filter(Boolean))];
}

let rules = [];
let monitor = null;
let timeoutId = 0;
let service = null;

export function currentRules() { return rules; }

/** Watch the rules directory so atomic saves also reload. */
export function startRuleConfig(dir, onChanged) {
    stopRuleConfig();
    service = Gio.DBusExportedObject.wrapJSObject(`<node>
      <interface name="org.gnome.Shell.Extensions.WindowDecorations">
        <method name="ListApps"><arg type="s" direction="out"/></method>
      </interface>
    </node>`, {
        ListApps: () => JSON.stringify(global.get_window_actors().flatMap(actor => {
            const win = actor.meta_window;
            return win ? [{title: win.title, identifiers: getWindowIdentifiers(win)}] : [];
        })),
    });
    service.export(Gio.DBus.session, '/org/gnome/Shell/Extensions/WindowDecorations');
    const path = GLib.build_filenamev([
        GLib.get_home_dir(), '.dotfiles', 'nix', 'nixos', 'pkgs', 'window-decorations', 'config.json',
    ]);
    const file = Gio.File.new_for_path(path);
    const bundled = dir.get_child('config.json');
    rules = parseRules(bundled.query_exists(null)
        ? new TextDecoder().decode(bundled.load_contents(null)[1])
        : '{"rules":[{"match":["*"],"radius":16}]}');
    const reload = () => {
        try {
            const [, contents] = file.load_contents(null);
            rules = parseRules(new TextDecoder().decode(contents));
            onChanged();
        } catch (error) {
            console.warn(`[WindowDecorations] ${path}: ${String(error)}. Keeping last valid rules.`);
        }
    };
    if (file.query_exists(null))
        reload();
    if (!file.get_parent().query_exists(null))
        return;
    try {
        monitor = file.get_parent().monitor_directory(Gio.FileMonitorFlags.WATCH_MOVES, null);
        monitor.connect('changed', (_monitor, changed, other) => {
            if (!changed.equal(file) && !other?.equal(file)) return;
            if (timeoutId) GLib.source_remove(timeoutId);
            timeoutId = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 200, () => {
                timeoutId = 0;
                reload();
                return GLib.SOURCE_REMOVE;
            });
        });
    } catch (error) {
        console.error(`[WindowDecorations] Cannot watch ${path}: ${String(error)}`);
    }
}

export function stopRuleConfig() {
    service?.unexport();
    service = null;
    monitor?.cancel();
    monitor = null;
    if (timeoutId) GLib.source_remove(timeoutId);
    timeoutId = 0;
    rules = [];
}
