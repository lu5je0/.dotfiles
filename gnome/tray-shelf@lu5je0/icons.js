import GdkPixbuf from 'gi://GdkPixbuf';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import St from 'gi://St';

import {pixmap} from './model.js';

export function namedIcon(name) {
    if (name.startsWith('/'))
        return new Gio.FileIcon({file: Gio.File.new_for_path(name)});
    return new Gio.ThemedIcon({name});
}

export function trayIcon(props, override, size) {
    if (override)
        return namedIcon(override);

    const attention = props.Status === 'NeedsAttention' &&
        (props.AttentionIconName || props.AttentionIconPixmap?.length);
    const name = attention ? props.AttentionIconName : props.IconName;
    if (name?.startsWith('/'))
        return namedIcon(name);
    if (name && props.IconThemePath?.startsWith('/')) {
        const theme = new St.IconTheme();
        theme.set_search_path([props.IconThemePath]);
        const info = theme.lookup_icon_for_scale(name, size, 1, 0);
        const path = info?.get_filename();
        if (path)
            return namedIcon(path);
    }

    const images = attention ? props.AttentionIconPixmap : props.IconPixmap;
    const image = pixmap(images ?? [], size);
    if (image) {
        const {width, height, rgba} = image;
        return GdkPixbuf.Pixbuf.new_from_bytes(new GLib.Bytes(rgba),
            GdkPixbuf.Colorspace.RGB, true, 8, width, height, width * 4);
    }
    return namedIcon(name || props.Id || 'application-x-executable-symbolic');
}
