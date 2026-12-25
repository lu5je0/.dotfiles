import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

// The preferences service and the compositor run in different processes.
// Monitor only this file, including atomic replacements.
export const behavior = Gio.File.new_for_path(GLib.build_filenamev([
    GLib.get_user_config_dir(), 'glass-dock.json',
]));

export function loadBehavior() {
    const defaults = {intellihide: false, allMonitors: true};
    try {
        const [, bytes] = behavior.load_contents(null);
        const saved = JSON.parse(new TextDecoder().decode(bytes));
        for (const key of Object.keys(defaults)) {
            if (typeof saved[key] === 'boolean')
                defaults[key] = saved[key];
        }
    } catch (e) {
        if (!e.matches?.(Gio.IOErrorEnum, Gio.IOErrorEnum.NOT_FOUND))
            console.warn('Glass Dock', e.message);
    }
    return defaults;
}

export function setBehavior(name, enabled) {
    const values = loadBehavior();
    if (values[name] === enabled)
        return;
    values[name] = enabled;
    behavior.replace_contents(new TextEncoder().encode(JSON.stringify(values, null, 2) + '\n'),
        null, false, Gio.FileCreateFlags.PRIVATE, null);
}
