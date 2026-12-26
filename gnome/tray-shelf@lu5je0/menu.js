import GLib from 'gi://GLib';
import St from 'gi://St';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';

import {menuLabel} from './model.js';

const IFACE = 'com.canonical.dbusmenu';

// A tray click reaches the app over D-Bus, without a Wayland input serial.
export function noteActivation(item, request) {
    const manager = Main.extensionManager.lookup('stage-manager@lu5je0')?.stateObj;
    const cancel = manager?.expectTrayActivation?.(item.bus);
    if (cancel)
        request.catch(cancel);
}

export class AppMenu {
    constructor(item, anchor, manager, fallback, parentMenu) {
        this.item = item;
        this.parentMenu = parentMenu;
        this._submenus = new Map();
        this._path = item.props.Menu;
        this._menu = new PopupMenu.PopupMenu(anchor, 0.5, St.Side.TOP);
        this._menu.actor.add_style_class_name('panel-menu');
        Main.uiGroup.add_child(this._menu.actor);
        this._menu.actor.hide();
        manager.addMenu(this._menu);
        // Keep the tray's modal grab so dismissing the app menu returns to it.
        if (parentMenu) {
            this._menu.connect('open-state-changed', (_menu, open) => {
                if (parentMenu.isOpen)
                    parentMenu.actor.opacity = open ? 0 : 255;
            });
        }
        this._menu.connect('menu-closed', () => this.destroy());
        this._unsubscribe = item.subscribe(this._path, IFACE, (_bus, _sender, _path, _iface, signal, args) => {
            if (!this._menu?.isOpen)
                return;
            if (signal === 'LayoutUpdated') {
                const [, parent] = args.deepUnpack();
                const sub = this._submenus.get(parent);
                if (sub) {
                    if (sub.isOpen)
                        this._load(sub, parent, false).catch(console.warn);
                    return;
                }
            } else if (signal !== 'ItemsPropertiesUpdated') {
                return;
            }
            this._load(this._menu, 0, false).catch(console.warn);
        });
        this._load(this._menu, 0, true).then(() => {
            if (this._menu && !this._menu.open()) {
                this.destroy();
                fallback();
            }
        }).catch(() => {
            if (this._menu) {
                this.destroy();
                fallback();
            }
        });
    }

    _call(method, args, reply) {
        return this.item.call(method, args, IFACE, this._path, reply);
    }

    async _load(menu, parent, opening) {
        const request = Symbol();
        menu.shelfRequest = request;
        if (opening) {
            await this._call('AboutToShow', new GLib.Variant('(i)', [parent]), '(b)')
                .catch(() => {});
        }
        if (!this._menu || menu.shelfRequest !== request)
            return;
        const [, [, , children]] = await this._call('GetLayout',
            new GLib.Variant('(iias)', [parent, 1, []]), '(u(ia{sv}av))');
        if (!this._menu || menu.shelfRequest !== request)
            return;

        menu.removeAll();
        for (const [id, props, nested] of children) {
            if (props.visible === false)
                continue;
            if (props.type === 'separator') {
                menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
                continue;
            }

            const label = menuLabel(props.label ?? '');
            let row;
            if (props['children-display'] === 'submenu' || nested.length) {
                row = new PopupMenu.PopupSubMenuMenuItem(label);
                this._submenus.set(id, row.menu);
                row.menu.addMenuItem(new PopupMenu.PopupMenuItem('…', {reactive: false}));
                row.menu.connect('open-state-changed', (sub, open) => {
                    if (open)
                        this._load(sub, id, true).catch(console.warn);
                });
                row.connect('destroy', () => {
                    row.menu.shelfRequest = null;
                    this._submenus.delete(id);
                });
            } else {
                row = new PopupMenu.PopupMenuItem(label);
                row.connect('activate', () => {
                    const args = new GLib.Variant('(isvu)', [id, 'clicked',
                        new GLib.Variant('i', 0), global.get_current_time()]);
                    const request = this._call('Event', args);
                    if (!props['toggle-type'])
                        noteActivation(this.item, request);
                    request.catch(console.warn);
                });
                if (props['toggle-state'] === 1)
                    row.setOrnament(props['toggle-type'] === 'radio'
                        ? PopupMenu.Ornament.DOT : PopupMenu.Ornament.CHECK);
            }
            menu.addMenuItem(row);
            row.setSensitive(props.enabled !== false);
        }
    }

    destroy() {
        if (!this._menu)
            return;
        const menu = this._menu;
        this._menu = null;
        this._unsubscribe();
        this._unsubscribe = null;
        this.item = null;
        menu.destroy();
    }
}
