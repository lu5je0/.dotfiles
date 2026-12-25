import Cairo from 'cairo';
import Cogl from 'gi://Cogl';
import GDesktopEnums from 'gi://GDesktopEnums';
import GdkPixbuf from 'gi://GdkPixbuf';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Shell from 'gi://Shell';
import St from 'gi://St';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';

import {contrast, fadeHeight, luma, opacity, sampleStrip} from './contrast.js';

function paintShade(area) {
    const cr = area.get_context();
    const [, height] = area.get_surface_size();
    const gradient = new Cairo.LinearGradient(0, 0, 0, height);
    for (let i = 0; i <= 32; i++)
        gradient.addColorStopRGBA(i / 32, 0, 0, 0, opacity(i / 32));
    cr.setSource(gradient);
    cr.paint();
    cr.$dispose();
}

async function thumbnail(file, cancel) {
    const stream = await file.read_async(GLib.PRIORITY_LOW, cancel);
    try {
        return await new Promise((resolve, reject) => {
            GdkPixbuf.Pixbuf.new_from_stream_at_scale_async(stream, 320, 320, true, cancel,
                (_source, result) => {
                    try {
                        resolve(GdkPixbuf.Pixbuf.new_from_stream_finish(result));
                    } catch (error) {
                        reject(error);
                    }
                });
        });
    } finally {
        stream.close(null);
    }
}

export default class GradientPanel extends Extension {
    enable() {
        this.shade = new St.DrawingArea({name: 'gradient-panel-shade', reactive: false});
        this.shade.connect('repaint', paintShade);
        Shell.util_set_hidden_from_pick(this.shade, true);
        Main.layoutManager._backgroundGroup.add_child(this.shade);
        Main.panel.add_style_class_name('gradient-panel');
        Main.layoutManager.connectObject('monitors-changed', () => this.sync(), this.shade);
        Main.panel.connectObject('notify::height', () => this.sync(), this.shade);
        Main.overview.connectObject(
            'showing', () => this.apply(),
            'hiding', () => this.apply(), this.shade);
        this.sync();
    }

    sync() {
        const layout = Main.layoutManager;
        const monitor = layout.primaryMonitor;
        const manager = layout._bgManagers[layout.primaryIndex];
        if (manager !== this.manager) {
            this.manager?.disconnectObject(this.shade);
            this.manager = manager;
            manager?.connectObject('changed', () => this.updateContrast(), this.shade);
        }
        if (!monitor)
            return;
        this.shade.set_position(monitor.x, monitor.y);
        this.shade.set_size(monitor.width, fadeHeight(Main.panel.height));
        this.updateContrast();
    }

    async updateContrast() {
        this.cancel?.cancel();
        const cancel = this.cancel = new Gio.Cancellable();
        const bg = this.manager?.backgroundActor?.content.background;
        const monitor = Main.layoutManager.primaryMonitor;
        this.palette ??= {darkInk: false, shade: true};
        this.apply();
        if (!bg || !monitor)
            return;
        try {
            if (bg._file && bg._style !== GDesktopEnums.BackgroundStyle.NONE) {
                const image = await thumbnail(bg._file, cancel);
                if (cancel.is_cancelled())
                    return;
                this.palette = sampleStrip(image, monitor, Main.panel.height,
                    bg._style === GDesktopEnums.BackgroundStyle.ZOOM);
            } else {
                const [, color] = Cogl.Color.from_string(bg._settings.get_string('primary-color'));
                this.palette = contrast([luma(color.red, color.green, color.blue)]);
            }
        } catch (error) {
            if (cancel.is_cancelled())
                return;
            // Dynamic XML wallpapers may not have a static preview.
            this.palette = {darkInk: false, shade: true};
        }
        this.apply();
    }

    apply() {
        const desktop = !Main.overview.visibleTarget;
        if (desktop && this.palette?.darkInk)
            Main.panel.add_style_class_name('dark-ink');
        else
            Main.panel.remove_style_class_name('dark-ink');
        this.shade.visible = desktop && !!this.palette?.shade;
    }

    disable() {
        this.cancel?.cancel();
        this.manager?.disconnectObject(this.shade);
        this.manager = null;
        this.shade.destroy();
        this.shade = this.palette = this.cancel = null;
        Main.panel.remove_style_class_name('dark-ink');
        Main.panel.remove_style_class_name('gradient-panel');
    }
}
