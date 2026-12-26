import Adw from 'gi://Adw?version=1';
import Gio from 'gi://Gio';
import Gtk from 'gi://Gtk?version=4.0';
import {ExtensionPreferences} from 'resource:///org/gnome/Shell/Extensions/js/extensions/prefs.js';
import {loadBehavior, setBehavior} from './options.js';

// At fractional scales GTK's opaque region can cover the popup's partially
// painted edge pixels. Two translucent fills keep the backdrop composited
// there while the combined interior rounds to fully opaque.
function stylePositionMenu(row) {
    row.add_css_class('glass-dock-position');
    const provider = new Gtk.CssProvider();
    provider.load_from_string(`
        .glass-dock-position popover > contents {
            --fill: alpha(var(--popover-bg-color), 0.99);
            background-color: var(--fill);
            background-image: linear-gradient(var(--fill), var(--fill));
        }
    `);
    row.connect('realize', () => Gtk.StyleContext.add_provider_for_display(
        row.get_display(), provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION));
    row.connect('unrealize', () =>
        Gtk.StyleContext.remove_provider_for_display(row.get_display(), provider));
}

export default class GlassDockPreferences extends ExtensionPreferences {
    fillPreferencesWindow(window) {
        const settings = this.getSettings();
        window.title = '拓展坞设置';
        window.set_default_size(520, 690);
        const page = new Adw.PreferencesPage();
        window.add(page);
        const group = title => {
            const section = new Adw.PreferencesGroup({title});
            page.add(section);
            return section;
        };
        const layout = group('布局');
        const positions = ['bottom', 'left', 'right'];
        const position = new Adw.ComboRow({
            title: '屏幕位置', model: Gtk.StringList.new(['底部', '左侧', '右侧']),
            selected: positions.indexOf(settings.get_string('position')),
        });
        stylePositionMenu(position);
        position.connect('notify::selected', () =>
            settings.set_string('position', positions[position.selected]));
        layout.add(position);
        const size = new Adw.ActionRow({title: '图标大小'});
        const scale = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, 28, 80, 1);
        scale.set_size_request(154, -1);
        scale.set_round_digits(0);
        scale.set_value(settings.get_int('icon-size'));
        scale.set_valign(Gtk.Align.CENTER);
        const amount = new Gtk.Label({width_chars: 2, label: String(settings.get_int('icon-size'))});
        const reset = new Gtk.Button({
            icon_name: 'edit-undo-symbolic', valign: Gtk.Align.CENTER,
            tooltip_text: '恢复默认大小', css_classes: ['flat'],
        });
        reset.connect('clicked', () => settings.reset('icon-size'));
        scale.connect('value-changed', () => settings.set_int('icon-size', Math.round(scale.get_value())));
        settings.connect('changed::icon-size', () => {
            const value = settings.get_int('icon-size');
            scale.set_value(value);
            amount.label = String(value);
        });
        settings.connect('changed::position', () =>
            position.selected = positions.indexOf(settings.get_string('position')));
        for (const child of [scale, amount, reset])
            size.add_suffix(child);
        layout.add(size);

        const policy = loadBehavior();
        const choice = (section, key, title, subtitle = '') => {
            const row = new Adw.SwitchRow({title, subtitle});
            if (key in policy) {
                row.active = policy[key];
                row.connect('notify::active', () => setBehavior(key, row.active));
            } else {
                settings.bind(key, row, 'active', Gio.SettingsBindFlags.DEFAULT);
            }
            section.add(row);
        };
        choice(layout, 'allMonitors', '在所有显示器上显示');
        choice(layout, 'show-folders', '显示下载和废纸篓');
        const behavior = group('窗口与动画');
        choice(behavior, 'intellihide', '自动避让', '与窗口重叠时隐藏。将指针移到屏幕边缘可暂时显示。');
        choice(behavior, 'launch-animation', '启动时弹跳');
        choice(behavior, 'magnification', '悬停时放大');
        choice(group('外观'), 'refraction', '液态玻璃折射', '根据下方的窗口和壁纸实时调整边缘。');
    }
}
