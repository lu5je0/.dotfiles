import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import GObject from 'gi://GObject';
import Meta from 'gi://Meta';
import Mtk from 'gi://Mtk';
import Shell from 'gi://Shell';
import St from 'gi://St';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as AppFavorites from 'resource:///org/gnome/shell/ui/appFavorites.js';
import {AppMenu} from 'resource:///org/gnome/shell/ui/appMenu.js';
import * as DND from 'resource:///org/gnome/shell/ui/dnd.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';

import {Badges, indicator, placeIndicator} from './badges.js';
import {behavior, loadBehavior} from './options.js';
import {Glass} from './glass.js';
import {TrashDrop} from './trash.js';
import {badgeMetrics, favoriteDrop, geometry, overlaps, iconProfile, itemsFor, PERIOD, rise, snapToTexture, tileCenter, tileMetrics, wave} from './model.js';

const Mode = Clutter.AnimationMode;
// wl-clipboard uses a temporary Wayland surface to get clipboard access.
const WL_CLIPBOARD = 'io.github.bugaevc.wl-clipboard';
const folders = {
    '#downloads': ['folder-download', '下载'],
    '#trash': ['user-trash', '废纸篓'],
    '#applications': ['view-app-grid-symbolic', '显示应用程序'],
};

function animate() {
    const settings = St.Settings.get();
    return settings.enable_animations && settings.reducedMotion !== St.ReducedMotion.REDUCE;
}

// Mutter 51's first override-cursor handler provides the global startup wait
// cursor. Leave startup sequences, per-client cursors and drag shapes intact.
class LaunchCursor {
    constructor(changed) {
        this.backend = global.backend;
        this.tracker = Shell.WindowTracker.get_default();
        this.id = this.tracker.connect('startup-sequence-changed', () => {
            this.sync();
            changed();
        });
        this.sync();
    }

    sync() {
        this.pending = new Set();
        for (const sequence of this.tracker.get_startup_sequences()) {
            const id = sequence.get_application_id();
            if (id && !sequence.get_completed())
                this.pending.add(GLib.path_get_basename(id));
        }
        if (!this.pending.size) {
            this.restore();
            return;
        }
        if (this.blocked || this.backend.emit('override-cursor') !== Clutter.CursorType.WAIT)
            return;
        const handler = GObject.signal_handler_find(this.backend, {signalId: 'override-cursor'});
        if (handler) {
            GObject.signal_handler_block(this.backend, handler);
            this.blocked = handler;
        }
    }

    restore() {
        if (this.blocked && GObject.signal_handler_is_connected(this.backend, this.blocked))
            GObject.signal_handler_unblock(this.backend, this.blocked);
        this.blocked = 0;
    }

    destroy() {
        this.tracker.disconnect(this.id);
        this.restore();
    }
}

function slotStart(slot, span) {
    return Math.round(slot.center - span / 2);
}

class Tile {
    constructor(dock, item) {
        this.dock = dock;
        this.id = item.id;
        this.app = item.app;
        this.label = this.app?.get_name() ?? folders[this.id][1];
        this.button = new St.Button({
            accessible_name: this.label, can_focus: true, track_hover: true,
            button_mask: St.ButtonMask.PRIMARY | St.ButtonMask.MIDDLE | St.ButtonMask.SECONDARY,
        });
        this.box = new Clutter.Actor({layout_manager: new Clutter.FixedLayout()});
        this.button.set_child(this.box);
        // Shell shutdown can dispose the actor before the extension is disabled.
        this.button.connect('destroy', () => {
            this.measurement?.cancel();
            this.cancelBounce();
        });
        this.dot = indicator();
        this.box.add_child(this.dot);
        dock.root.add_child(this.button);
        this.button.connect('notify::hover', () => dock.hover(this));
        this.button.connect('notify::pressed', () => {
            if (this.button.pressed)
                dock.clearTip();
            this.dim.set_enabled(this.button.pressed);
        });
        this.button.connect('clicked', (_b, button) => this.activate(button));
        this.button.connect('popup-menu', () => {
            this.popup();
            return true;
        });
        this.button.animateLaunch = () => this.launch();
        if (this.app && !this.app.is_window_backed()) {
            this.button._delegate = this;
            const drag = DND.makeDraggable(this.button, {dragActorOpacity: 230});
            drag.connect('drag-begin', () => dock.owner.beginDrag(this));
            drag.connect('drag-end', () => dock.owner.endDrag());
        }
    }

    getDragActor() {
        return this.app.create_icon_texture(this.icon.icon_size);
    }

    getDragActorSource() {
        return this.icon;
    }

    layout(g, slot, first) {
        const old = this.g;
        this.g = g;
        this.slot = slot;
        const {size, pitch, vertical, depth} = g;
        const span = Math.ceil(pitch);
        const pos = slotStart(slot, span);
        const w = vertical ? depth : span;
        const h = vertical ? span : depth;
        this.button.set_size(w, h);
        this.box.set_size(w, h);
        const x = vertical ? 0 : pos;
        const y = vertical ? pos : 0;
        // Like Dash to Dock, target the entire app button. Use its resting
        // stage coordinates so auto-hide cannot move the target off screen.
        this.iconGeometry = new Mtk.Rectangle({x: g.x + x, y: g.y + y, width: w, height: h});
        if (first || !animate()) {
            this.button.set_position(x, y);
        } else if (old.x !== g.x || old.y !== g.y || this.button.x !== x || this.button.y !== y) {
            // A centred row changes its origin as items are inserted. Keep
            // surviving icons at their previous screen positions on frame one.
            const fromX = this.button.x + old.x - g.x;
            const fromY = this.button.y + old.y - g.y;
            this.button.remove_transition('x');
            this.button.remove_transition('y');
            this.button.set_position(fromX, fromY);
            this.button.ease({x, y, duration: 220, mode: Mode.EASE_OUT_CUBIC});
        }
        if (!this.icon) {
            const initial = tileMetrics(g, this.profile, this.id === '#applications').icon;
            this.icon = this.app ? this.app.create_icon_texture(initial)
                : new St.Icon({icon_name: folders[this.id][0], icon_size: initial});
            this.box.add_child(this.icon);
            this.dim = new Clutter.BrightnessContrastEffect();
            this.dim.set_brightness(-0.33);
            this.icon.add_effect(this.dim);
            this.dim.set_enabled(false);
            this.measureIcon();
        }
        this.size = size;
        this.placeIcon();
        placeIndicator(this.dot, g, span);
        this.dot.visible = !!this.app && this.app.state === Shell.AppState.RUNNING;
        this.updateBadge(this.dock.owner.badges.counts.get(this.id) ?? 0);
        if (first) {
            this.button.opacity = 0;
            this.button.ease({opacity: 255, duration: 180, mode: Mode.EASE_OUT_QUAD});
        }
        if (!this.timeline)
            this.float(0);
    }

    // Sample the theme's alpha bounds once, off the paint path. Resizing or
    // moving the Dock reuses this result without reading the GPU texture.
    measureIcon() {
        const gicon = this.icon.gicon;
        if (!gicon)
            return;
        const info = this.dock.iconTheme.lookup_by_gicon(gicon, 64, St.IconLookupFlags.FORCE_SIZE);
        if (!info)
            return;
        const request = this.measurement = new Gio.Cancellable();
        info.load_icon_async(request, (source, result) => {
            if (request.is_cancelled() || this.dock.disposed)
                return;
            this.measurement = null;
            let image;
            try {
                image = source.load_icon_finish(result);
            } catch {
                return; // St.Icon can still display its fallback.
            }
            this.profile = iconProfile(image.get_pixels(), image.width, image.height,
                image.rowstride, image.n_channels);
            this.placeIcon();
        });
    }

    placeIcon() {
        const {icon, x, y} = tileMetrics(this.g, this.profile, this.id === '#applications');
        if (this.icon.icon_size !== icon)
            this.icon.icon_size = icon;
        this.icon.set_size(icon, icon);
        this.icon.set_position(x, y);
        const center = tileCenter(this.g);
        this.icon.set_pivot_point((center.x - x) / icon, (center.y - y) / icon);
    }

    updateBadge(count) {
        if (!count) {
            this.badge?.hide();
            this.button.accessible_name = this.label;
            return;
        }
        if (!this.badge) {
            this.badge = new St.Bin({child: new St.Label()});
            this.box.add_child(this.badge);
        }
        const {height, width, offset, font, text} = badgeMetrics(this.size, count);
        const {x: cx, y: cy} = tileCenter(this.g);
        const x = snapToTexture(cx + offset + height / 2 - width, this.g.scale);
        const y = snapToTexture(cy - offset - height / 2, this.g.scale);
        this.badge.style = `background-color: #f33930; border-radius: ${height / 2}px;`;
        this.badge.child.style = `font-size: ${font}px; font-weight: 500; color: white;`;
        this.badge.child.text = text;
        this.badge.set_position(x, y);
        this.badge.set_size(width, height);
        this.badge.set_pivot_point((cx - x) / width, (cy - y) / height);
        this.badge.set_scale(this.icon.scale_x, this.icon.scale_y);
        this.badge.set_translation(this.icon.translation_x, this.icon.translation_y, 0);
        this.badge.show();
        this.button.accessible_name = `${this.label}，${count} 条通知`;
    }

    float(distance) {
        const {vertical, sign} = this.g;
        this.icon.set_translation(vertical ? sign * distance : 0, vertical ? 0 : sign * distance, 0);
        this.badge?.set_translation(vertical ? sign * distance : 0, vertical ? 0 : sign * distance, 0);
    }

    magnify(scale, shift) {
        const {vertical, sign} = this.g;
        const out = sign * (scale - 1) * this.size * 0.48;
        this.box.ease({
            translation_x: vertical ? out : shift, translation_y: vertical ? shift : out,
            duration: 155, mode: Mode.EASE_OUT_CUBIC,
        });
        this.icon.ease({scale_x: scale, scale_y: scale, duration: 155, mode: Mode.EASE_OUT_CUBIC});
        this.badge?.ease({scale_x: scale, scale_y: scale, duration: 155, mode: Mode.EASE_OUT_CUBIC});
        this.dot.ease({translation_x: vertical ? -out : 0, translation_y: vertical ? 0 : -out,
            duration: 155, mode: Mode.EASE_OUT_CUBIC});
    }

    launch() {
        if (this.timeline || !animate() || !this.dock.settings.get_boolean('launch-animation'))
            return;
        this.timeline = new Clutter.Timeline({actor: this.button, duration: PERIOD, repeat_count: -1});
        this.timeline.connect('new-frame', t => {
            if (this.timeline === t)
                this.float(rise(t.get_progress(), this.size));
        });
        this.timeline.connect('completed', t => {
            if (this.timeline !== t)
                return;
            // A previous process can report STOPPED while a new instance
            // of the same desktop file is still starting.
            const pending = this.app?.state === Shell.AppState.STARTING ||
                this.dock.cursor.pending.has(this.id);
            if (!pending || t.get_current_repeat() >= 28)
                this.stop();
        });
        this.timeline.start();
    }

    cancelBounce() {
        const timeline = this.timeline;
        this.timeline = null;
        timeline?.stop();
    }

    stop() {
        this.cancelBounce();
        this.float(0);
    }

    activate(button) {
        if (button === 3) {
            this.popup();
            return;
        }
        const app = this.app;
        if (!app) {
            if (this.id === '#applications') {
                Main.overview.showApps();
                return;
            }
            const downloads = GLib.get_user_special_dir(GLib.UserDirectory.DIRECTORY_DOWNLOAD) ?? GLib.get_home_dir();
            const uri = this.id === '#trash' ? 'trash:///' : Gio.File.new_for_path(downloads).get_uri();
            Gio.AppInfo.launch_default_for_uri_async(uri, global.create_app_launch_context(0, -1), null,
                (_source, result) => {
                    try {
                        Gio.AppInfo.launch_default_for_uri_finish(result);
                    } catch (e) {
                        Main.notifyError(this.label, e.message);
                    }
                });
            return;
        }
        const mods = Clutter.get_current_event()?.get_state() ?? 0;
        const extra = button === 2 || (mods & (Clutter.ModifierType.CONTROL_MASK | Clutter.ModifierType.SHIFT_MASK));
        if (!extra && this.dock.cursor.pending.has(this.id) && !app.get_n_windows())
            return;
        if (app.state === Shell.AppState.STOPPED) {
            const tray = Main.extensionManager.lookup('tray-shelf@lu5je0')?.stateObj;
            const alt = Clutter.ModifierType.MOD1_MASK | Clutter.ModifierType.SUPER_MASK;
            if (button === 1 && !extra && !(mods & alt) && tray?.activateWineApp?.(app))
                return;
            this.launch();
        }
        const openNew = extra && app.can_open_new_window() && app.state === Shell.AppState.RUNNING;
        let cancel;
        if (button === 2 && (openNew || app.state === Shell.AppState.STOPPED)) {
            const manager = Main.extensionManager.lookup('stage-manager@lu5je0')?.stateObj;
            cancel = manager?.expectDockWindow?.(app);
        }
        try {
            if (openNew)
                app.open_new_window(-1);
            else
                app.activate();
        } catch (error) {
            cancel?.();
            throw error;
        }
    }

    popup() {
        if (this.app)
            this.dock.popup(this.button, this.app);
    }

    destroy() {
        this.button.destroy();
    }
}

export default class GlassDock extends Extension {
    enable() {
        this.disposed = false;
        this.settings = this.getSettings();
        this.system = Shell.AppSystem.get_default();
        this.favorites = AppFavorites.getAppFavorites();
        this.iconTheme = St.IconTheme.new();
        this.views = new Map();
        this.iconTargets = new Map();
        this.badges = new Badges((id, count) => {
            for (const view of this.views.values()) {
                if (!view.disposed)
                    view.tiles.get(id)?.updateBadge(count);
            }
        });
        this.watched = new Map();
        Object.assign(this, loadBehavior());
        this.policyMonitor = behavior.monitor_file(Gio.FileMonitorFlags.NONE, null);
        this.starting = new Set();
        this.signals = [];
        this.cursor = new LaunchCursor(() => this._queue());
        this.trashDrop = new TrashDrop(this);
        this.dash = Main.overview.dash;
        this.dashVisible = this.dash.visible;
        this.dash.hide();
        const listen = (obj, sig, fn) => this.signals.push([obj, obj.connect(sig, fn)]);
        const queue = () => this._queue();
        listen(Main.layoutManager.uiGroup, 'destroy', () => this.cancelUpdates());
        listen(this.favorites, 'changed', queue);
        listen(this.iconTheme, 'changed', () => {
            for (const view of this.views.values()) {
                for (const tile of view.tiles.values()) {
                    tile.measurement?.cancel();
                    tile.measureIcon();
                }
            }
        });
        listen(this.system, 'installed-changed', queue);
        listen(this.system, 'app-state-changed', (_system, app) => {
            if (app.state === Shell.AppState.STARTING) {
                this.starting.add(app);
                for (const view of this.views.values())
                    view.tiles.get(app.get_id())?.launch();
            } else {
                this.starting.delete(app);
            }
            queue();
        });
        listen(this.settings, 'changed', queue);
        listen(this.policyMonitor, 'changed', () => {
            const options = loadBehavior();
            if (options.intellihide === this.intellihide && options.allMonitors === this.allMonitors)
                return;
            Object.assign(this, options);
            this.syncWatches();
            this._queue();
        });
        listen(Main.layoutManager, 'monitors-changed', queue);
        listen(Shell.WindowTracker.get_default(), 'tracked-windows-changed', queue);
        listen(global.display, 'window-entered-monitor', (_display, _index, win) => {
            if (this.iconTargets.has(win))
                this.syncIconTarget(win);
        });
        listen(Main.layoutManager.panelBox, 'notify::height', queue);
        listen(Main.overview, 'showing', () => {
            this.inOverview = true;
            this.updateVisibility();
        });
        listen(Main.overview, 'hiding', () => {
            this.inOverview = false;
            this.updateVisibility();
        });
        this.inOverview = Main.overview.visible;
        listen(global.display, 'in-fullscreen-changed', () => this.updateVisibility());
        listen(global.workspace_manager, 'active-workspace-changed', () => this.queueOverlap());
        listen(global.display, 'window-created', (_d, win) => this.watch(win));
        this.syncWatches();
        this._sync();
    }

    get primary() {
        return this.views.get(Main.layoutManager.primaryIndex);
    }

    showPreferences() {
        // Use the installed prefs module even when the active Shell only
        // discovered the new file after this login.
        Gio.DBus.session.call('org.gnome.Shell.Extensions', '/org/gnome/Shell/Extensions',
            'org.gnome.Shell.Extensions', 'OpenExtensionPrefs',
            new GLib.Variant('(ssa{sv})', [this.uuid, '', {}]), null,
            Gio.DBusCallFlags.NONE, -1, null).catch(e => Main.notifyError('拓展坞设置', e.message));
    }

    watch(win) {
        if (!this.intellihide || this.watched.has(win) ||
            ![Meta.WindowType.NORMAL, Meta.WindowType.DIALOG, Meta.WindowType.MODAL_DIALOG].includes(win.get_window_type()))
            return;
        const changed = () => this.queueOverlap();
        const ids = ['position-changed', 'size-changed', 'notify::minimized', 'workspace-changed', 'notify::wm-class']
            .map(sig => win.connect(sig, changed));
        ids.push(win.connect('unmanaged', () => {
            this.unwatch(win);
            changed();
        }));
        this.watched.set(win, ids);
        changed();
    }

    unwatch(win) {
        for (const id of this.watched.get(win))
            win.disconnect(id);
        this.watched.delete(win);
    }

    syncWatches() {
        if (this.intellihide) {
            for (const actor of global.get_window_actors())
                this.watch(actor.meta_window);
        } else {
            for (const win of this.watched.keys())
                this.unwatch(win);
        }
    }

    queueOverlap() {
        if (this.overlapId || !this.intellihide || this.disposed)
            return;
        this.overlapId = GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, () => {
            this.overlapId = 0;
            this.updateVisibility();
            return GLib.SOURCE_REMOVE;
        });
    }

    updateVisibility() {
        for (const view of this.views.values())
            view._syncVisibility();
    }

    beginDrag(tile) {
        this.drag = tile;
        for (const view of this.views.values()) {
            view.clearTip();
            view._wave(null);
        }
        tile.button.opacity = 100;
    }

    endDrag() {
        if (!this.drag)
            return;
        this.drag.button.opacity = 255;
        this.drag = null;
        for (const view of this.views.values()) {
            view.marker.hide();
            view.checkPointer();
        }
    }

    _queue() {
        if (this.disposed || this.pending)
            return;
        this.pending = GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, () => {
            this.pending = 0;
            this._sync();
            return GLib.SOURCE_REMOVE;
        });
    }

    _sync() {
        const layout = Main.layoutManager;
        const monitors = this.allMonitors ? layout.monitors : [layout.primaryMonitor].filter(Boolean);
        for (const [index, view] of this.views) {
            if (!monitors.some(m => m.index === index)) {
                this.endDrag();
                this.views.delete(index);
                view.destroy();
            }
        }
        const favorites = this.favorites.getFavorites();
        const running = this.system.get_running().filter(a => a.get_windows().some(w =>
            !w.skip_taskbar && !w.customJS_ding?.desktopWindow &&
            w.get_window_type() === Meta.WindowType.NORMAL && w.get_wm_class() !== WL_CLIPBOARD));
        const launching = [...this.cursor.pending].map(id => this.system.lookup_app(id)).filter(Boolean);
        const items = itemsFor(favorites, [...running, ...this.starting, ...launching],
            this.settings.get_boolean('show-folders'));
        for (const monitor of monitors) {
            if (!this.views.has(monitor.index))
                this.views.set(monitor.index, new DockView(this));
            this.views.get(monitor.index).layout(monitor, items);
        }
        for (const actor of global.get_window_actors())
            this.syncIconTarget(actor.meta_window);
    }

    syncIconTarget(win) {
        const view = this.views.get(win.get_monitor()) ?? this.primary;
        const app = view && !win.skip_taskbar && win.get_wm_class() !== WL_CLIPBOARD
            ? Shell.WindowTracker.get_default().get_window_app(win) : null;
        const rect = app && view.tiles.get(app.get_id())?.iconGeometry;
        let target = this.iconTargets.get(win);
        if (!rect) {
            if (target)
                this.releaseIconTarget(win, target);
            return;
        }
        if (target?.rect.equal(rect))
            return;
        if (!target) {
            const [set, previous] = win.get_icon_geometry();
            const id = win.connect('unmanaged', () => this.iconTargets.delete(win));
            target = {previous: set ? previous : null, id};
            this.iconTargets.set(win, target);
        }
        win.set_icon_geometry(rect);
        target.rect = rect;
    }

    releaseIconTarget(win, target) {
        win.disconnect(target.id);
        this.iconTargets.delete(win);
        const [set, current] = win.get_icon_geometry();
        if (set && current.equal(target.rect))
            win.set_icon_geometry(target.previous);
    }

    cancelUpdates() {
        this.disposed = true;
        if (this.pending)
            GLib.source_remove(this.pending);
        this.pending = 0;
        if (this.overlapId)
            GLib.source_remove(this.overlapId);
        this.overlapId = 0;
    }

    disable() {
        this.cancelUpdates();
        for (const [obj, id] of this.signals)
            obj.disconnect(id);
        this.signals = [];
        this.trashDrop.destroy();
        for (const [win, target] of this.iconTargets)
            this.releaseIconTarget(win, target);
        this.endDrag();
        for (const win of this.watched.keys())
            this.unwatch(win);
        for (const view of this.views.values())
            view.destroy();
        this.views.clear();
        this.policyMonitor.cancel();
        this.badges.destroy();
        this.cursor.destroy();
        this.starting.clear();
        if (this.dashVisible)
            this.dash.show();
        this.settings = this.system = this.cursor = this.favorites = this.dash = this.iconTheme = null;
    }
}

class DockView {
    constructor(owner) {
        this.owner = owner;
        this.settings = owner.settings;
        this.iconTheme = owner.iconTheme;
        this.cursor = owner.cursor;
        this.tiles = new Map();
        this.root = new St.Widget({name: 'glassDock', reactive: true, track_hover: true, layout_manager: new Clutter.FixedLayout()});
        this.root.connect('destroy', () => {
            // On Shell shutdown the UI may be destroyed before disable().
            // A normal monitor removal marks the view disposed first.
            if (!this.disposed)
                owner.cancelUpdates();
            this.disposed = true;
            this.cancelTimers();
        });
        this.reserve = new St.Widget({reactive: false});
        // Overview DND uses PickMode.ALL, including transparent, non-reactive struts.
        Shell.util_set_hidden_from_pick(this.reserve, true);
        this.glass = new Glass(this.root);
        this.menus = new PopupMenu.PopupMenuManager(this.root);
        this.dividers = [];
        Main.layoutManager.addChrome(this.reserve, {affectsStruts: true});
        Main.layoutManager.addChrome(this.root);
        this.tip = new St.Label({
            style: 'padding: 5px 11px; font-size: 13px; color: white; background-color: rgba(28,30,36,0.91); border-radius: 10px;',
            visible: false,
        });
        Main.layoutManager.addChrome(this.tip);
        for (const axis of ['x', 'y']) {
            this.root.connect('notify::translation-' + axis, () => {
                // Keep the lens over the part of the desktop it currently covers.
                this._clipSlide();
                this.glass.follow(this.root);
            });
        }
        this.root._delegate = this;
        this.marker = new St.Widget({visible: false, style: 'background-color: #69aaff; border-radius: 1px;'});
        this.root.add_child(this.marker);
        this.edge = new St.Widget({reactive: true, track_hover: true, visible: false});
        Main.layoutManager.addChrome(this.edge);
        this.root.connect('notify::hover', () => this.checkPointer());
        this.edge.connect('notify::hover', () => this.checkPointer());
    }

    clearMenu() {
        this.menu?.destroy();
        this.menu = null;
    }

    popup(button, app = null) {
        this.clearTip();
        // Keep only one source registered so moving across the row cannot
        // switch an application menu to settings without a secondary click.
        if (this.menu?.sourceActor !== button) {
            this.clearMenu();
            const side = St.Side[this.position.toUpperCase()];
            if (app) {
                this.menu = new AppMenu(button, side, {
                    favoritesSection: true,
                    showSingleWindows: true,
                });
                this.menu.setApp(app);
            } else {
                this.menu = new PopupMenu.PopupMenu(button, 0.5, side);
                this.menu.addAction('拓展坞设置', () => this.owner.showPreferences());
            }
            this.menu.actor.hide();
            button.connectObject('destroy', () => this.clearMenu(), this.menu.actor);
            this.menu.connect('open-state-changed', () => this.checkPointer());
            Main.uiGroup.add_child(this.menu.actor);
            this.menus.addMenu(this.menu);
        }
        this.menu.open();
    }

    layoutDividers(items) {
        const {pitch, slots, vertical, depth} = this.g;
        const span = Math.ceil(pitch);
        let n = 0;
        for (const [i, item] of items.entries()) {
            if (!item.separator)
                continue;
            // The shader paints a hairline. Use exactly the space between
            // neighbouring buttons for its secondary-click target.
            const start = slotStart(slots[i - 1], span) + span;
            const width = slotStart(slots[i], span) - start;
            if (width <= 0)
                continue;
            if (!this.dividers[n]) {
                const button = new St.Button({
                    accessible_name: '拓展坞设置',
                    button_mask: St.ButtonMask.SECONDARY,
                });
                button.connect('clicked', () => this.popup(button));
                this.root.add_child(button);
                this.dividers.push(button);
            }
            const button = this.dividers[n++];
            button.set_position(vertical ? 0 : start, vertical ? start : 0);
            button.set_size(vertical ? depth : width, vertical ? width : depth);
        }
        while (this.dividers.length > n)
            this.dividers.pop().destroy();
    }

    _clipSlide() {
        const {root, monitor, g} = this;
        if (!root.translation_x && !root.translation_y) {
            root.remove_clip();
            return;
        }
        // A neighbouring output shares stage coordinates with this Dock.
        root.set_clip(monitor.x - g.x - root.translation_x, monitor.y - g.y - root.translation_y,
            monitor.width, monitor.height);
    }

    layout(monitor, items) {
        this.monitor = monitor;
        this.panelHeight = monitor.index === Main.layoutManager.primaryIndex
            ? Math.max(0, Main.layoutManager.panelBox.height) : 0;
        const position = this.settings.get_string('position');
        const panel = this.panelHeight;
        const requested = this.settings.get_int('icon-size');
        const g = geometry(monitor, panel, items, requested, position);
        const sideChanged = this.position !== position;
        const moved = !this.g || this.g.x !== g.x || this.g.y !== g.y ||
            this.g.width !== g.width || this.g.height !== g.height || sideChanged;
        if (moved)
            this.clearTip();
        if (sideChanged)
            this.clearMenu();
        this.g = g;
        this.position = position;
        this.root.set_size(g.width, g.height);
        this.root.set_position(g.x, g.y);
        this._clipSlide();
        const reserve = this.owner.intellihide ? 0 : g.reserve;
        this.reserve.set_size(g.vertical ? reserve : monitor.width, g.vertical ? monitor.height : reserve);
        this.reserve.set_position(position === 'right' ? monitor.x + monitor.width - reserve : monitor.x,
            g.vertical ? monitor.y : monitor.y + monitor.height - reserve);
        const edgeX = position === 'right' ? monitor.x + monitor.width - 1 : monitor.x;
        this.edge.set_position(g.vertical ? edgeX : g.x, g.vertical ? g.y : monitor.y + monitor.height - 1);
        this.edge.set_size(g.vertical ? 1 : g.width, g.vertical ? g.height : 1);
        this.glass.layout(g, this.settings.get_boolean('refraction'), this.settings.get_boolean('magnification'));
        this.layoutDividers(items);
        const old = this.tiles;
        this.tiles = new Map();
        for (const [i, item] of items.entries()) {
            const current = old.get(item.id);
            const reuse = current && current.app === item.app;
            const tile = reuse ? current : new Tile(this, item);
            if (reuse)
                old.delete(item.id);
            this.tiles.set(item.id, tile);
            tile.layout(g, g.slots[i], !reuse || sideChanged);
            if (!this.settings.get_boolean('launch-animation'))
                tile.stop();
            else if (!reuse && item.app?.state === Shell.AppState.STARTING)
                tile.launch();
        }
        for (const tile of old.values())
            tile.destroy();
        this._wave([...this.tiles.values()].find(tile => tile.button.hover) ?? null);
        this._syncVisibility(sideChanged);
    }


    dropSite(source, x, y) {
        if (source !== this.owner.drag || !source || !global.settings.is_writable('favorite-apps'))
            return null;
        const {vertical, pitch, slots} = this.g;
        const along = vertical ? y : x;
        const favorites = this.owner.favorites.getFavorites().map(app => app.get_id());
        const last = slots[favorites.length - 1];
        if (along > (last?.center ?? slots[0].center) + pitch / 2)
            return null;
        const index = favorites.findIndex((_id, i) => along < slots[i].center);
        const pos = index === -1 ? (last?.center ?? slots[0].center - pitch) + pitch / 2
            : slots[index].center - pitch / 2;
        return {favorites, index: index < 0 ? favorites.length : index, pos: Math.round(pos)};
    }

    handleDragOver(source, _actor, x, y) {
        const site = this.dropSite(source, x, y);
        this.marker.visible = !!site;
        if (!site)
            return DND.DragMotionResult.NO_DROP;
        const {vertical, depth} = this.g;
        this.root.set_child_above_sibling(this.marker, null);
        this.marker.set_position(vertical ? 6 : site.pos - 1, vertical ? site.pos - 1 : 6);
        this.marker.set_size(vertical ? depth - 12 : 2, vertical ? 2 : depth - 12);
        return DND.DragMotionResult.MOVE_DROP;
    }

    acceptDrop(source, _actor, x, y) {
        const site = this.dropSite(source, x, y);
        if (!site)
            return false;
        const ids = global.settings.get_strv('favorite-apps');
        return global.settings.set_strv('favorite-apps',
            favoriteDrop(ids, site.favorites, source.id, site.index));
    }

    cancelTimers() {
        if (this.pointerTimer)
            GLib.source_remove(this.pointerTimer);
        if (this.timeout)
            GLib.source_remove(this.timeout);
        this.pointerTimer = this.timeout = 0;
    }

    checkPointer() {
        if (this.disposed || !this.owner.intellihide)
            return;
        if (this.pointerTimer)
            GLib.source_remove(this.pointerTimer);
        this.pointerTimer = 0;
        if (this.root.hover || this.owner.drag || this.menu?.isOpen)
            return;
        const atEdge = this.edge.hover;
        this.pointerTimer = GLib.timeout_add(GLib.PRIORITY_DEFAULT, atEdge ? 140 : 320, () => {
            this.pointerTimer = 0;
            this.revealed = this.edge.hover && this.edge.visible;
            this._syncVisibility();
            return GLib.SOURCE_REMOVE;
        });
    }

    _syncVisibility(force = false) {
        if (this.disposed)
            return;
        const blocked = this.owner.inOverview || this.monitor.inFullscreen;
        const workspace = global.workspace_manager.get_active_workspace();
        let covered = false;
        if (!blocked && this.owner.intellihide) {
            for (const win of this.owner.watched.keys()) {
                if (!win.minimized && !win.customJS_ding?.desktopWindow &&
                    win.located_on_workspace(workspace) && win.showing_on_its_workspace() &&
                    overlaps(win.get_frame_rect(), this.g) && win.get_wm_class() !== WL_CLIPBOARD) {
                    covered = true;
                    break;
                }
            }
        }
        if (!covered || force)
            this.revealed = false;
        this.edge.visible = covered;
        const interacting = this.root.hover || this.owner.drag || this.owner.trashDrop.active || this.menu?.isOpen;
        this._visible(!blocked && (!covered || this.revealed || !!interacting), force);
    }
    _visible(visible, force = false) {
        if (this.disposed || (!force && this.shown === visible))
            return;
        this.shown = visible;
        const g = this.g;
        if (!g)
            return;
        this.clearTip();
        if (!visible)
            this.menu?.close();
        const shift = -g.sign * (g.depth + g.margin + 12);
        const prop = g.vertical ? 'translation_x' : 'translation_y';
        if (force) {
            this.root.remove_all_transitions();
            this.root.set_translation(0, 0, 0);
            this.root[prop] = shift;
        }
        this.root.show();
        this.root.ease({
            [prop]: visible ? 0 : shift,
            opacity: visible ? 255 : 0,
            duration: visible ? 310 : 200,
            mode: visible ? Mode.EASE_OUT_QUART : Mode.EASE_IN_OUT_CUBIC,
            onComplete: () => {
                if (!this.shown)
                    this.root.hide();
            },
        });
    }

    _wave(tile) {
        const active = tile && this.settings.get_boolean('magnification');
        if (!this.magnified && !active)
            return;
        this.magnified = !!active;
        const monitor = this.monitor;
        const span = this.g.vertical ? monitor.height - this.panelHeight : monitor.width;
        const frames = wave(this.g.slots, this.g.pitch, tile?.slot.center ?? 0,
            active ? 1 : 0, Math.max(0, (span - this.g.extent) / 2 - 4));
        const end = frames.at(-1);
        this.glass.expand(Math.max(0, end.offset + (end.scale - 1) * this.g.pitch / 2));
        let i = 0;
        for (const item of this.tiles.values()) {
            const {scale, offset} = frames[i++];
            item.magnify(scale, offset);
        }
    }

    hover(tile) {
        if (this.owner.drag || this.tiles.get(tile.id) !== tile)
            return;
        this.clearTip();
        const over = this.shown && tile.button.hover;
        this._wave(over ? tile : null);
        if (!over || this.menu?.isOpen)
            return;
        this.timeout = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 240, () => {
            this.timeout = 0;
            if (!tile.button.hover || !this.shown || !tile.button.mapped)
                return GLib.SOURCE_REMOVE;
            this.tip.text = tile.label;
            this.tip.show();
            const [w, h] = this.tip.get_preferred_size().slice(2);
            const [x, y] = tile.icon.get_transformed_position();
            const [iw, ih] = tile.icon.get_transformed_size();
            const m = this.monitor;
            const tx = this.g.vertical ? (this.g.sign === 1 ? x + iw + 14 : x - w - 14) : x + (iw - w) / 2;
            const ty = this.g.vertical ? y + (ih - h) / 2 : y - h - 14;
            this.tip.set_position(Math.round(Math.max(m.x, Math.min(tx, m.x + m.width - w))),
                Math.round(Math.max(m.y, Math.min(ty, m.y + m.height - h))));
            return GLib.SOURCE_REMOVE;
        });
    }

    clearTip() {
        if (this.timeout) {
            GLib.source_remove(this.timeout);
            this.timeout = 0;
        }
        this.tip.hide();
    }


    destroy() {
        this.disposed = true;
        this.cancelTimers();
        this.clearTip();
        this.clearMenu();
        this.shown = false;
        const tiles = this.tiles;
        this.tiles = new Map();
        for (const tile of tiles.values())
            tile.destroy();
        for (const actor of [this.tip, this.root, this.reserve, this.edge]) {
            Main.layoutManager.removeChrome(actor);
            actor.destroy();
        }
    }
}
