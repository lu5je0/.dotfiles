import Cairo from 'cairo';
import Clutter from 'gi://Clutter';
import Shell from 'gi://Shell';
import St from 'gi://St';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import {MonitorGroup} from 'resource:///org/gnome/shell/ui/workspaceAnimation.js';

import {alpha, fadeHeight} from './contrast.js';

function paintShade(area) {
    const cr = area.get_context();
    const [, height] = area.get_surface_size();
    const gradient = new Cairo.LinearGradient(0, 0, 0, height);
    for (let i = 0; i < alpha.length; i++)
        gradient.addColorStopRGBA((i + 0.5) / alpha.length, 0, 0, 0, alpha[i] / 255);
    cr.setSource(gradient);
    cr.paint();
    cr.$dispose();
}

export default class GradientPanel extends Extension {
    enable() {
        this.shade = new St.DrawingArea({name: 'gradient-panel-shade', reactive: false});
        this.shade.connect('repaint', paintShade);
        Shell.util_set_hidden_from_pick(this.shade, true);
        Main.layoutManager._backgroundGroup.add_child(this.shade);
        Main.panel.add_style_class_name('gradient-panel');
        Main.layoutManager.connectObject('monitors-changed', () => this.sync(), this.shade);
        // Shell builds a separate desktop for each sliding workspace. Put the
        // same gradient just above its wallpaper, below desktop icons and apps.
        Main.uiGroup.connectObject('child-added', (_parent, actor) => {
            if (!(actor instanceof MonitorGroup) || actor.index !== Main.layoutManager.primaryIndex)
                return;
            for (const group of actor._workspaceGroups) {
                const shade = new Clutter.Clone({source: this.shade});
                group._background.insert_child_at_index(shade, 1);
            }
        }, this.shade);
        this.sync();
    }

    sync() {
        const monitor = Main.layoutManager.primaryMonitor;
        this.shade.visible = !!monitor;
        if (!monitor)
            return;
        this.shade.set_position(monitor.x, monitor.y);
        this.shade.set_size(monitor.width, fadeHeight);
    }

    disable() {
        this.shade.destroy();
        this.shade = null;
        Main.panel.remove_style_class_name('gradient-panel');
    }
}
