import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

export function traySettings(extension) {
    const layout = extension.getSettings();
    const dir = GLib.build_filenamev([GLib.get_home_dir(), '.dotfiles', 'gnome', extension.uuid]);
    if (!GLib.file_test(dir, GLib.FileTest.IS_DIR))
        return {layout, icons: layout};

    const file = GLib.build_filenamev([dir, 'config.ini']);
    const backend = Gio.keyfile_settings_backend_new(file, layout.path, 'tray-shelf');
    const icons = Gio.Settings.new_full(layout.settings_schema, backend, null);
    if (!GLib.file_test(file, GLib.FileTest.EXISTS))
        icons.set_value('icons', layout.get_value('icons'));
    return {layout, icons};
}
