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

let rules = null;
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
        GLib.get_home_dir(), '.dotfiles', 'gnome', 'window-decorations@lu5je0', 'config.json',
    ]);
    const file = Gio.File.new_for_path(path);
    const bundled = dir.get_child('config.json');
    const read = source => parseRules(new TextDecoder().decode(source.load_contents(null)[1]));
    const defaults = () => bundled.query_exists(null) ? read(bundled) : parseRules('{"rules":[]}');
    const load = previous => {
        if (!file.query_exists(null))
            return defaults();
        try {
            return read(file);
        } catch (error) {
            console.warn(`[WindowDecorations] ${path}: ${String(error)}. Keeping last valid rules.`);
            return previous ?? defaults();
        }
    };
    rules = load(null);
    if (!file.get_parent().query_exists(null))
        return;
    try {
        monitor = file.get_parent().monitor_directory(Gio.FileMonitorFlags.WATCH_MOVES, null);
        monitor.connect('changed', (_monitor, changed, other) => {
            if (!changed.equal(file) && !other?.equal(file)) return;
            if (timeoutId) GLib.source_remove(timeoutId);
            timeoutId = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 200, () => {
                timeoutId = 0;
                rules = load(rules);
                onChanged();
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
    rules = null;
}
