import Cairo from 'cairo';
import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Shell from 'gi://Shell';
import St from 'gi://St';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';

import type Meta from 'gi://Meta';
import {popupLeft, ringFrame, ringSteps, type Ring} from './linux.ts';

type Theme = 'dark' | 'white';
const RING_WIDTH = 2.2;

const PROGRAM = '@panel-stats-gpui@';

Gio._promisify(Gio.DataInputStream.prototype, 'read_line_async');
const TRANSITION_MS = 250;

type Status = {rings: Ring[]; cpu: number; memory: number; theme: Theme};

function drawing(parent: Clutter.Actor, style: string,
    paint: (cr: Cairo.Context, width: number, height: number) => void) {
    const area = new St.DrawingArea({style});
    parent.add_child(area);
    area.connect('repaint', () => {
        const cr = area.get_context();
        try {
            paint(cr, ...area.get_surface_size());
        } finally {
            cr.$dispose();
        }
    });
    return area;
}

function setColor(cr: Cairo.Context, color: string) {
    const rgb = Number.parseInt(color.slice(1), 16);
    cr.setSourceRGB((rgb >> 16) / 255, ((rgb >> 8) & 255) / 255, (rgb & 255) / 255);
}

function drawRings(cr: Cairo.Context, width: number, height: number, rings: Ring[], statusTheme: Theme) {
    const scale = Math.min(width, height) / 16;
    cr.translate(width / 2, height / 2);
    cr.scale(scale, scale);
    cr.setLineWidth(RING_WIDTH);
    cr.setLineCap(Cairo.LineCap.ROUND);

    for (const {radius, sweep, color: [r, g, b]} of rings) {
        if (statusTheme === 'white')
            cr.setSourceRGBA(1, 1, 1, 0.48);
        else
            setColor(cr, '#4d555e');
        cr.arc(0, 0, radius, 0, 2 * Math.PI);
        cr.stroke();
        if (sweep <= 0)
            continue;

        const start = -Math.PI / 2;
        // 弧长趋近 0 时淡出圆头，避免最后一帧突然消失。
        cr.setSourceRGBA(r / 255, g / 255, b / 255, Math.min(1, sweep / 0.05));
        cr.arc(0, 0, radius, start, start + sweep);
        cr.stroke();
    }
}

export default class PanelStats extends Extension {
    private indicator?: Indicator;

    enable() {
        this.indicator = new Indicator(this.uuid);
    }

    disable() {
        this.indicator?.destroy();
        this.indicator = undefined;
    }
}

class Indicator {
    private _button: PanelMenu.Button;

    private _rings: St.DrawingArea;
    private _frame: Ring[] = [];
    private _panelCpu?: number;
    private _panelMemory?: number;
    private _theme: Theme = 'dark';
    private _animationId = 0;
    private _cancel = new Gio.Cancellable();
    private _process?: Gio.Subprocess;
    private _created: number;
    private _dragEnd: number;
    private _map: number;
    private _pid = 0;
    private _iconTheme = new St.IconTheme();
    private _apps = 0;
    private _window?: Meta.Window;
    private _visible = false;
    private _fade = 0;

    constructor(uuid: string) {
        const button = this._button = new PanelMenu.Button(0.16, '系统监控', true);
        button.add_style_class_name('panel-stats');
        const click = new Clutter.ClickGesture();
        click.set_recognize_on_press(true);
        click.connect('recognize', () => this.toggle());
        button.add_action(click);
        button.connect('key-press-event', (_button, event) => {
            if (![Clutter.KEY_Return, Clutter.KEY_space].includes(event.get_key_symbol()))
                return Clutter.EVENT_PROPAGATE;
            this.toggle();
            return Clutter.EVENT_STOP;
        });
        this._rings = drawing(button, 'width: 16px; height: 16px;', (cr, w, h) =>
            drawRings(cr, w, h, this._frame, this._theme));
        Main.panel.addToStatusArea(uuid, button, 1, 'left');
        // Mutter applies its initial placement after window-created.
        this._map = global.window_manager.connect('map', (_wm, actor) => {
            if (this._visible && this._window && actor.get_meta_window() === this._window)
                this.show(this._window);
        });
        this._dragEnd = global.display.connect('grab-op-end', (_display, win) => {
            if (win !== this._window || !this._visible)
                return;
            const rect = win.get_frame_rect();
            const area = Main.layoutManager.getWorkAreaForMonitor(win.get_monitor());
            const x = Math.max(area.x, Math.min(rect.x, area.x + area.width - rect.width));
            const y = Math.max(area.y, Math.min(rect.y, area.y + area.height - rect.height));
            if (x !== rect.x || y !== rect.y)
                win.move_frame(true, x, y);
        });
        this._created = global.display.connect('window-created', (_display, win) => {
            if (!this._pid || this._pid !== win.get_pid())
                return;
            this._window = win;
            win.connect('unmanaged', () => {
                if (this._window === win)
                    this._window = undefined;
            });
            win.hide_from_window_list();
            this.skipEffect(win);
            if (!this._visible)
                win.inhibit_mapped();
        });
        this._apps = Shell.AppSystem.get_default().connect('app-state-changed', () => {
            if (this._visible)
                this.sendApps();
        });
        this.start();
    }

    private sendApps() {
        const rows: [number[], string, string][] = [];
        for (const app of Shell.AppSystem.get_default().get_running()) {
            const icon = app.get_app_info()?.get_icon();
            const path = icon && this._iconTheme.lookup_by_gicon(icon, 32, 0 as St.IconLookupFlags)?.get_filename();
            if (path)
                rows.push([app.get_pids(), app.get_name(), path]);
        }
        this.command('apps ' + JSON.stringify(rows));
    }

    private skipEffect(win: Meta.Window) {
        const actor = win.get_compositor_private<Meta.WindowActor>();
        if (actor)
            Main.wm.skipNextEffect(actor);
    }

    private show(win: Meta.Window) {
        const actor = win.get_compositor_private<Meta.WindowActor>();
        if (!actor)
            return;
        this._fade++;
        // A cold map can precede get_compositor_private(). Cancel any application
        // zoom before the first paint, then use the panel menu's zero-rise fade.
        actor.remove_all_transitions();
        actor.set_scale(1, 1);
        actor.set_translation(0, 0, 0);
        actor.opacity = 0;
        const button = this._button;
        const [x, y] = button.get_transformed_position();
        const monitor = Main.layoutManager.findIndexForActor(button);
        const area = Main.layoutManager.getWorkAreaForMonitor(monitor);
        const rect = win.get_frame_rect();
        const left = popupLeft(x + button.width / 2, area.x, area.width, rect.width);
        const top = Math.max(area.y, Math.min(y + button.height + 5, area.y + area.height - rect.height));
        this.skipEffect(win);
        win.change_workspace(global.workspace_manager.get_active_workspace());
        win.move_frame(false, left, Math.round(top));
        win.make_above();
        if (win.is_mapped_inhibited())
            win.uninhibit_mapped();
        Main.activateWindow(win);
        actor.ease({
            opacity: 255, duration: 150, mode: Clutter.AnimationMode.EASE_OUT_QUAD,
        });
    }

    private hide() {
        const win = this._window;
        this._visible = false;
        if (!win || win.is_mapped_inhibited())
            return;
        const actor = win.get_compositor_private<Meta.WindowActor>();
        const serial = ++this._fade;
        actor.remove_transition('opacity');
        actor.ease({
            opacity: 0, duration: 150, mode: Clutter.AnimationMode.EASE_OUT_QUAD,
            onComplete: () => {
                if (this._visible || this._window !== win || this._fade !== serial)
                    return;
                this.skipEffect(win);
                win.inhibit_mapped();
            },
        });
    }

    toggle() {
        if (!this._process)
            this.start();
        if (!this._process)
            return;
        this._visible = !this._visible;
        this.command(this._visible ? 'show' : 'hide');
        if (this._visible)
            this.sendApps();
        try {
            if (!this._visible)
                this.hide();
            else if (this._window)
                this.show(this._window);
        } catch (error) {
            this.hide();
            console.error(error);
        }
    }

    private command(line: string) {
        try {
            this._process?.get_stdin_pipe()!.write_all(new TextEncoder().encode(line + '\n'), null);
        } catch (error) {
            console.error(error);
        }
    }

    private async start() {
        try {
            const proc = this._process = Gio.Subprocess.new([PROGRAM, '--monitor'],
                Gio.SubprocessFlags.STDIN_PIPE | Gio.SubprocessFlags.STDOUT_PIPE);
            const stream = new Gio.DataInputStream({base_stream: proc.get_stdout_pipe()!});
            const decoder = new TextDecoder();
            while (!this._cancel.is_cancelled()) {
                const [bytes] = await stream.read_line_async(GLib.PRIORITY_DEFAULT, this._cancel);
                if (!bytes)
                    break;
                const message = JSON.parse(decoder.decode(bytes));
                if ('pid' in message) {
                    this._pid = message.pid;
                    if (!this._pid) {
                        this._window = undefined;
                        this._visible = false;
                    }
                } else if (message.action === 'monitor') {
                    const apps = Shell.AppSystem.get_default();
                    const app = apps.lookup_app('io.missioncenter.MissionCenter.desktop') ??
                        apps.lookup_app('org.gnome.SystemMonitor.desktop');
                    if (app)
                        app.activate();
                    else
                        Main.notify('未找到系统监视器');
                } else if (message.error)
                    Main.notify('系统监控', message.error);
                else if (message.hide && this._visible)
                    this.hide();
                else if (message.rings)
                    this._updateRings(message);
            }
        } catch (error) {
            if (!this._cancel.is_cancelled())
                Main.notify('系统监控异常', String(error));
        } finally {
            this._process = undefined;
            this._window = undefined;
            this._visible = false;
        }
    }

    _stopAnimation() {
        if (this._animationId) {
            GLib.Source.remove(this._animationId);
            this._animationId = 0;
        }
    }

    _updateRings({cpu, memory, theme, rings: to}: Status) {
        const animate = this._frame.length === to.length && this._theme === theme;
        this._theme = theme;
        if (animate && cpu === this._panelCpu && memory === this._panelMemory)
            return;

        this._panelCpu = cpu;
        this._panelMemory = memory;
        this._button.accessible_name = `CPU ${cpu ?? '–'}%，内存 ${memory ?? '–'}%`;

        this._stopAnimation();
        const from = this._frame;
        if (!animate || !this._rings.mapped || !St.Settings.get().enable_animations ||
            St.Settings.get().reduced_motion === St.ReducedMotion.REDUCE) {
            this._frame = to;
            this._rings.queue_repaint();
            return;
        }

        const scale = St.ThemeContext.get_for_stage(global.stage).scale_factor;
        const frameMs = Math.ceil(TRANSITION_MS / ringSteps(from, to, scale));
        const start = GLib.get_monotonic_time();
        this._animationId = GLib.timeout_add(GLib.PRIORITY_DEFAULT, frameMs, () => {
            const elapsed = (GLib.get_monotonic_time() - start) / 1000;
            this._frame = ringFrame(from, to, elapsed / TRANSITION_MS);
            this._rings.queue_repaint();
            if (elapsed < TRANSITION_MS)
                return GLib.SOURCE_CONTINUE;

            this._animationId = 0;
            return GLib.SOURCE_REMOVE;
        });
    }


    destroy() {
        this._fade++;
        Shell.AppSystem.get_default().disconnect(this._apps);
        global.display.disconnect(this._created);
        global.display.disconnect(this._dragEnd);
        global.window_manager.disconnect(this._map);
        if (this._window)
            this.skipEffect(this._window);
        this._stopAnimation();
        this._cancel.cancel();
        this._process?.get_stdin_pipe()?.close(null);
        this._button.destroy();
    }
}
