import Clutter from 'gi://Clutter';
import GLib from 'gi://GLib';
import Meta from 'gi://Meta';
import Shell from 'gi://Shell';
import St from 'gi://St';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as DND from 'resource:///org/gnome/shell/ui/dnd.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';

import {Watcher} from './watcher.js';
import {AppMenu, noteActivation} from './menu.js';
import {trayIcon} from './icons.js';
import {traySettings} from './settings.js';
import {destination, gridColumns, gridDestination, move, textureSize, wineMenuPosition, wineTrayItem} from './model.js';

const ICON_SIZE = 16;

function bounds(actor) {
    const [left] = actor.get_transformed_position();
    const [width] = actor.get_transformed_size();
    return {left, center: left + width / 2, right: left + width};
}

export default class TrayShelf extends Extension {
    enable() {
        this._settings = traySettings(this);
        this._entries = new Map();
        this._watcher = new Watcher(item => this._update(item), item => this._remove(item));
        this._arrow = new PanelMenu.Button(0.5, '托盘');
        this._arrow.add_style_class_name('tray-shelf-chevron');
        const chevron = new St.Icon({icon_size: ICON_SIZE,
            icon_name: 'pan-down-symbolic'});
        this._arrow.add_child(chevron);
        this._arrow.menu.actor.add_style_class_name('tray-shelf-popup');
        this._arrow.menu.connect('open-state-changed', (_menu, open) => {
            chevron.icon_name = open ? 'pan-up-symbolic' : 'pan-down-symbolic';
            if (!open && this._appMenu?.parentMenu)
                this._appMenu.destroy();
        });
        Main.panel.addToStatusArea(this.uuid, this._arrow, 0, 'right');
        this._strip = new St.BoxLayout();
        this._arrow.container.get_parent().insert_child_above(this._strip, this._arrow.container);
        this._manager = new PopupMenu.PopupMenuManager(this._arrow);
        this._grid = new St.BoxLayout({orientation: Clutter.Orientation.VERTICAL,
            style_class: 'tray-shelf-grid'});
        this._scroll = new St.ScrollView({child: this._grid, reactive: true,
            style_class: 'tray-shelf-scroll', overlay_scrollbars: true,
            hscrollbar_policy: St.PolicyType.NEVER, vscrollbar_policy: St.PolicyType.AUTOMATIC});
        this._arrow.menu.box.add_child(this._scroll);

        // PanelMenu.Button accepts every mouse button by default.
        this._arrow._clickGesture.set_required_button(Clutter.BUTTON_PRIMARY);
        this._contextMenu = new PopupMenu.PopupMenu(this._arrow, 0.5, St.Side.TOP);
        this._contextMenu.actor.add_style_class_name('panel-menu');
        Main.uiGroup.add_child(this._contextMenu.actor);
        this._contextMenu.actor.hide();
        // App menus can share the arrow anchor. Keep hover switching separate.
        this._contextManager = new PopupMenu.PopupMenuManager(this._arrow);
        this._contextManager.addMenu(this._contextMenu);
        this._contextMenu.addAction('管理托盘图标', () => this.openPreferences(),
            'preferences-system-symbolic');
        const secondary = new Clutter.ClickGesture({required_button: Clutter.BUTTON_SECONDARY});
        secondary.connect('recognize', () => this._contextMenu.toggle());
        this._arrow.add_action(secondary);
        this._settings.layout.connectObject('changed::layout', () => this._arrange(), this._arrow);
        this._settings.icons.connectObject('changed::icons', () => {
            for (const entry of this._entries.values())
                this._paint(entry);
        }, this._arrow);
        global.window_manager.connectObject('map', (_wm, actor) => {
            const win = actor.get_meta_window();
            if (win.get_client_type() !== Meta.WindowClientType.X11 ||
                win.get_window_type() !== Meta.WindowType.NORMAL)
                return;
            if (!win.is_skip_taskbar()) {
                const pending = this._wineActivation;
                if (pending && GLib.get_monotonic_time() < pending.until &&
                    win.get_wm_class()?.toLowerCase() === pending.exe) {
                    this._wineActivation = null;
                    Main.activateWindow(win);
                }
                return;
            }
            const anchor = this._wineMenu;
            if (!anchor || GLib.get_monotonic_time() > anchor.until)
                return;
            if (win.decorated || win.allows_resize() || !win.allows_move())
                return;
            const pos = wineMenuPosition(anchor, win.get_wm_class(), win.get_frame_rect());
            if (pos) {
                this._wineMenu = null;
                win.move_frame(false, pos.x, pos.y);
            }
        }, this._arrow);
        this._arrange();
    }

    // Called by the Dock only for a plain primary click on a non-running app.
    activateWineApp(app) {
        if (!this._watcher || app.state !== Shell.AppState.STOPPED)
            return false;
        const item = wineTrayItem(app, this._entries.keys());
        if (!item)
            return false;

        const exe = item.props.Id.toLowerCase();
        const now = GLib.get_monotonic_time();
        if (this._wineActivation?.exe === exe && this._wineActivation.until > now)
            return true;
        // A tray click can remap the X11 window without transferring focus.
        const pending = {exe, until: now + 1500000};
        this._wineActivation = pending;
        const [x, y] = global.get_pointer();
        item.call('Activate', new GLib.Variant('(ii)', [x, y])).catch(() => {
            if (this._wineActivation === pending) {
                this._wineActivation = null;
                app.activate();
            }
        });
        return true;
    }

    _update(item) {
        const id = item.props.Id || item.props.Title;
        if (!id || item.props.Status === 'Passive') {
            this._remove(item);
            return;
        }
        let entry = this._entries.get(item);
        if (!entry || entry.id !== id) {
            this._remove(item);
            entry = this._create(item, id);
            this._entries.set(item, entry);
            const layout = this._settings.layout.get_value('layout').deepUnpack();
            if (!layout.some(([key]) => key === id))
                this._save([...layout, [id, false]]);
            else
                this._arrange();
        }
        this._paint(entry);
    }

    _paint({item, button, icon, id}) {
        const overrides = this._settings.icons.get_value('icons').deepUnpack();
        const override = Object.hasOwn(overrides, id) ? overrides[id] : null;
        const theme = St.ThemeContext.get_for_stage(global.stage);
        const size = textureSize(ICON_SIZE, theme.scale_factor, icon.get_resource_scale());
        icon.gicon = trayIcon(item.props, override, size);
        button.accessible_name = item.props.Title || id;
        if (item.props.Status === 'NeedsAttention')
            button.add_style_pseudo_class('attention');
        else
            button.remove_style_pseudo_class('attention');
    }

    _create(item, id) {
        const icon = new St.Icon({icon_size: ICON_SIZE,
            fallback_icon_name: 'application-x-executable-symbolic'});
        const button = new St.Button({child: icon, style_class: 'tray-shelf-icon',
            can_focus: true, track_hover: true,
            button_mask: St.ButtonMask.PRIMARY | St.ButtonMask.MIDDLE | St.ButtonMask.SECONDARY});
        const entry = {item, id, button, icon};
        icon.connect('resource-scale-changed', () => this._paint(entry));
        St.ThemeContext.get_for_stage(global.stage).connectObject(
            'notify::scale-factor', () => this._paint(entry), icon);
        button.connect('clicked', (_actor, mouse) => this._click(entry, mouse));
        button.connect('scroll-event', (_actor, event) => {
            if (entry.hidden && this._scroll.vscrollbar_visible)
                return Clutter.EVENT_PROPAGATE;
            if (event.get_scroll_direction() === Clutter.ScrollDirection.SMOOTH) {
                const [dx, dy] = event.get_scroll_delta();
                const vertical = Math.abs(dy) >= Math.abs(dx);
                const delta = Math.round(-120 * (vertical ? dy : dx));
                if (delta)
                    item.call('Scroll', new GLib.Variant('(is)',
                        [delta, vertical ? 'vertical' : 'horizontal'])).catch(() => {});
            }
            return Clutter.EVENT_STOP;
        });

        button._delegate = {
            getDragActor: () => new Clutter.Clone({source: icon, width: icon.width, height: icon.height}),
            getDragActorSource: () => icon,
        };
        const drag = DND.makeDraggable(button, {dragActorOpacity: 210});
        drag.connect('drag-begin', () => this._beginDrag(entry));
        drag.connect('drag-end', () => this._endDrag());
        return entry;
    }

    _click(entry, mouse) {
        const {item, button, hidden} = entry;
        const [x, y] = global.get_pointer();
        const coords = new GLib.Variant('(ii)', [x, y]);
        this._wineMenu = null;
        if (mouse === Clutter.BUTTON_SECONDARY && item.props.XWine && !item.props.Menu) {
            const [left, top] = button.get_transformed_position();
            const [width, height] = button.get_transformed_size();
            this._wineMenu = {
                app: entry.id.toLowerCase(), until: GLib.get_monotonic_time() + 800000,
                area: Main.layoutManager.getWorkAreaForMonitor(Main.layoutManager.primaryIndex),
                x: Math.round(left + width / 2), y: Math.round(top + height),
            };
        }
        const parentMenu = hidden && mouse === Clutter.BUTTON_SECONDARY && !this._wineMenu
            ? this._arrow.menu : null;
        if (!parentMenu)
            this._arrow.menu.close({animate: false});
        this._appMenu?.destroy();
        this._appMenu = null;
        const context = () => {
            if (this._entries?.get(item) !== entry)
                return;
            const fallback = () => item.call('ContextMenu', coords).catch(() => {});
            const path = item.props.Menu;
            if (!path || path === '/' || path === '/NO_DBUSMENU')
                fallback();
            else
                this._appMenu = new AppMenu(item, hidden ? this._arrow : button,
                    this._manager, fallback, parentMenu);
        };
        if (mouse === Clutter.BUTTON_SECONDARY)
            context();
        else if (mouse === Clutter.BUTTON_MIDDLE)
            item.call('SecondaryActivate', coords).catch(() => {});
        else if (item.props.ItemIsMenu)
            context();
        else {
            const request = item.call('Activate', coords);
            noteActivation(item, request);
            request.catch(context);
        }
    }

    _save(layout) {
        this._settings.layout.set_value('layout', new GLib.Variant('a(sb)', layout));
    }

    _arrange() {
        const layout = this._settings.layout.get_value('layout').deepUnpack();
        const ordered = [...this._entries.values()];
        const positions = new Map(layout.map(([id, hidden], index) => [id, {index, hidden}]));
        const rank = entry => positions.get(entry.id)?.index ?? layout.length;
        ordered.sort((a, b) => rank(a) - rank(b));
        for (const entry of ordered)
            entry.hidden = positions.get(entry.id)?.hidden ?? false;
        const hidden = ordered.filter(entry => entry.hidden);
        this._hidden = hidden;
        this._pinned = ordered.filter(entry => !entry.hidden);
        for (const entry of ordered) {
            const parent = entry.button.get_parent();
            if (parent && (entry.hidden || parent !== this._strip))
                parent.remove_child(entry.button);
        }
        this._pinned.forEach(({button}, index) => {
            if (!button.get_parent())
                this._strip.add_child(button);
            this._strip.set_child_at_index(button, index);
        });

        this._grid.destroy_all_children();
        const columns = gridColumns(hidden.length);
        hidden.forEach(({button}, index) => {
            if (index % columns === 0)
                this._grid.add_child(new St.BoxLayout({style_class: 'tray-shelf-row'}));
            this._grid.get_last_child().add_child(button);
        });
        if (!hidden.length) {
            this._arrow.menu.close({animate: false});
            this._contextMenu.close({animate: false});
        }
        this._arrow.container.visible = hidden.length > 0;
    }

    _beginDrag(entry) {
        this._drag = entry;
        const [x, y] = Main.panel.get_transformed_position();
        const [width, height] = Main.panel.get_transformed_size();
        const monitor = Main.layoutManager.primaryMonitor;
        const targetHeight = monitor.y + monitor.height - y;
        this._target = new St.Widget({x, y, width, height: targetHeight, reactive: true});
        Main.uiGroup.add_child(this._target);
        const arrow = this._arrow.container.visible ? bounds(this._arrow) : null;
        const pinned = this._pinned.map(({id, button}) => ({id, ...bounds(button)}));
        let edge = 0;
        const where = (localX, localY) => {
            edge = 0;
            if (entry.hidden && localY >= height) {
                const [inside, gx, gy] = this._scroll.transform_stage_point(localX + x, localY + y);
                const {width: w, height: h} = this._scroll;
                if (!inside || gx < 0 || gx >= w || gy < 0 || gy >= h)
                    return null;
                edge = gy < h / 10 ? -1 : gy > h * 0.9 ? 1 : 0;
                const cells = this._hidden.map(({id, button}) => {
                    const [, top] = button.get_transformed_position();
                    const [, size] = button.get_transformed_size();
                    return {id, ...bounds(button), top, bottom: top + size};
                });
                const [, top] = this._scroll.get_transformed_position();
                return gridDestination(cells, entry.id, localX + x, localY + y, top, top + h);
            }
            return destination(localX + x, arrow, pinned, entry.id, entry.hidden, localY >= height);
        };
        const line = new St.Widget({style: 'background-color: #78aeff;', width: 2,
            height: height - 6, y: 3});
        this._target.add_child(line);
        line.hide();
        if (entry.hidden && this._scroll.vscrollbar_visible && this._grid.get_n_children() > 1) {
            const adjustment = this._scroll.vadjustment;
            const rowHeight = this._grid.get_child_at_index(1).y - this._grid.get_first_child().y;
            this._dragScroll = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 250, () => {
                if (edge) {
                    adjustment.value += edge * rowHeight;
                    const [px, py] = global.get_pointer();
                    this._target._delegate.handleDragOver(null, null, px - x, py - y);
                }
                return GLib.SOURCE_CONTINUE;
            });
        }
        this._target._delegate = {
            handleDragOver: (_source, _actor, localX, localY) => {
                const drop = where(localX, localY);
                if (drop?.hidden && !entry.hidden)
                    this._arrow.add_style_pseudo_class('drop');
                else
                    this._arrow.remove_style_pseudo_class('drop');
                line.visible = !!drop && (!drop.hidden || entry.hidden);
                if (!drop)
                    return DND.DragMotionResult.NO_DROP;
                if (drop.marker) {
                    line.set_position(drop.marker.x - x, drop.marker.top - y);
                    line.height = drop.marker.height;
                } else if (!drop.hidden) {
                    line.set_position((pinned.find(p => p.id === drop.before)?.left ??
                        pinned.at(-1)?.right ?? arrow?.right ?? x) - x, 3);
                    line.height = height - 6;
                }
                return DND.DragMotionResult.MOVE_DROP;
            },
            acceptDrop: (_source, _actor, localX, localY) => {
                const drop = where(localX, localY);
                if (!drop)
                    return false;
                const layout = this._settings.layout.get_value('layout').deepUnpack();
                this._save(move(layout, entry.id, drop.hidden, drop.before));
                if (!drop.hidden)
                    this._arrow.menu.close();
                return true;
            },
        };
    }

    _endDrag() {
        if (this._dragScroll) {
            GLib.Source.remove(this._dragScroll);
            this._dragScroll = 0;
        }
        this._arrow?.remove_style_pseudo_class('drop');
        this._target?.destroy();
        this._target = null;
        this._drag = null;
    }

    _remove(item) {
        const entry = this._entries.get(item);
        if (!entry)
            return;
        if (this._drag === entry)
            this._endDrag();
        if (this._appMenu?.item === item) {
            this._appMenu.destroy();
            this._appMenu = null;
        }
        this._entries.delete(item);
        entry.button.destroy();
        this._arrange();
    }

    disable() {
        this._wineActivation = null;
        this._wineMenu = null;
        this._watcher?.destroy();
        this._endDrag();
        this._appMenu?.destroy();
        this._contextMenu?.destroy();
        this._contextMenu = this._contextManager = null;
        this._strip?.destroy();
        this._arrow?.destroy();
        this._entries.clear();
        this._watcher = this._arrow = this._strip = this._settings = null;
        this._appMenu = this._manager = this._scroll = this._grid = this._pinned = this._hidden = null;
    }
}
