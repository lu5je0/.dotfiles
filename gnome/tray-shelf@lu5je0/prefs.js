import Adw from 'gi://Adw';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Gtk from 'gi://Gtk';

import {ExtensionPreferences} from 'resource:///org/gnome/Shell/Extensions/js/extensions/prefs.js';
import {traySettings} from './settings.js';

function action(icon, tooltip, callback) {
    const button = new Gtk.Button({icon_name: icon, tooltip_text: tooltip,
        valign: Gtk.Align.CENTER, css_classes: ['flat']});
    button.connect('clicked', callback);
    return button;
}

function iconRow(window, settings, id, hidden) {
    const row = new Adw.ExpanderRow({title: id, use_markup: false});
    const preview = new Gtk.Image({pixel_size: 24});
    row.add_prefix(preview);
    const pin = new Adw.SwitchRow({title: '固定在顶栏', active: !hidden});
    pin.connect('notify::active', () => {
        const layout = settings.layout.get_value('layout').deepUnpack();
        const item = layout.find(([key]) => key === id);
        if (item && item[1] === pin.active) {
            item[1] = !pin.active;
            settings.layout.set_value('layout', new GLib.Variant('a(sb)', layout));
        }
    });
    row.add_row(pin);
    const entry = new Adw.EntryRow({title: '主题图标名或绝对路径', show_apply_button: true});
    const theme = Gtk.IconTheme.get_for_display(window.get_display());
    const update = value => {
        entry.text = value;
        entry.remove_css_class('error');
        entry.tooltip_text = null;
        row.subtitle = value ? '自定义图标' : '应用默认图标';
        if (value.startsWith('/'))
            preview.set_from_file(value);
        else
            preview.set_from_icon_name(value || (theme.has_icon(id) ? id : 'application-x-executable-symbolic'));
    };
    const save = value => {
        const path = value.startsWith('/');
        if (value && !(path ? GLib.file_test(value, GLib.FileTest.IS_REGULAR) : theme.has_icon(value))) {
            entry.add_css_class('error');
            entry.tooltip_text = '找不到此图标，请检查名称或路径';
            return;
        }
        const icons = new Map(Object.entries(settings.icons.get_value('icons').deepUnpack()));
        if (value)
            icons.set(id, value);
        else
            icons.delete(id);
        settings.icons.set_value('icons', new GLib.Variant('a{ss}', Object.fromEntries(icons)));
        update(value);
    };
    entry.connect('apply', () => save(entry.text.trim()));
    entry.add_suffix(action('folder-open-symbolic', '选择本地图标', () => {
        const filter = new Gtk.FileFilter({name: 'SVG、PNG 或 WebP'});
        for (const type of ['image/svg+xml', 'image/png', 'image/webp'])
            filter.add_mime_type(type);
        const filters = new Gio.ListStore({item_type: Gtk.FileFilter});
        filters.append(filter);
        new Gtk.FileDialog({title: '选择托盘图标', filters}).open(window, null, (dialog, result) => {
            try {
                const file = dialog.open_finish(result);
                if (file.get_path())
                    save(file.get_path());
            } catch (error) {
                if (!error.matches(Gtk.DialogError, Gtk.DialogError.DISMISSED))
                    console.warn(error);
            }
        });
    }));
    entry.add_suffix(action('edit-undo-symbolic', '恢复应用图标', () => save('')));
    row.add_row(entry);
    const icons = settings.icons.get_value('icons').deepUnpack();
    update(Object.hasOwn(icons, id) ? icons[id] : '');
    return {row, pin};
}

export default class Preferences extends ExtensionPreferences {
    fillPreferencesWindow(window) {
        const settings = traySettings(this);
        const page = new Adw.PreferencesPage({title: '托盘', icon_name: 'view-grid-symbolic'});
        const group = new Adw.PreferencesGroup({title: '托盘图标'});
        page.add(group);
        window.add(page);
        const rows = new Map();
        const sync = () => {
            const layout = settings.layout.get_value('layout').deepUnpack();
            group.description = layout.length
                ? '展开应用可固定图标或更换图案。同一应用 ID 的图标共用设置。'
                : '应用首次显示托盘图标后会出现在这里。';
            for (const [id, hidden] of layout) {
                if (!rows.has(id)) {
                    const entry = iconRow(window, settings, id, hidden);
                    group.add(entry.row);
                    rows.set(id, entry);
                }
                rows.get(id).pin.active = !hidden;
            }
        };
        const signal = settings.layout.connect('changed::layout', sync);
        window.connect('close-request', () => {
            settings.layout.disconnect(signal);
            return false;
        });
        sync();
    }
}
