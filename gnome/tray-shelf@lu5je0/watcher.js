import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

import {endpoint} from './model.js';

const WATCHER = 'org.kde.StatusNotifierWatcher';
const ITEM = 'org.kde.StatusNotifierItem';
const PROPERTIES = 'org.freedesktop.DBus.Properties';
const XML = `<node><interface name="${WATCHER}">
    <method name="RegisterStatusNotifierItem"><arg type="s" direction="in"/></method>
    <method name="RegisterStatusNotifierHost"><arg type="s" direction="in"/></method>
    <property name="RegisteredStatusNotifierItems" type="as" access="read"/>
    <property name="IsStatusNotifierHostRegistered" type="b" access="read"/>
    <property name="ProtocolVersion" type="i" access="read"/>
    <signal name="StatusNotifierItemRegistered"><arg type="s"/></signal>
    <signal name="StatusNotifierItemUnregistered"><arg type="s"/></signal>
    <signal name="StatusNotifierHostRegistered"/>
    <signal name="StatusNotifierHostUnregistered"/>
</interface></node>`;

export class Item {
    constructor(bus, path, update, remove) {
        this.bus = bus;
        this.path = path;
        this._update = update;
        this._remove = remove;
        this._cancel = new Gio.Cancellable();
        this._subscriptions = [];
        this.subscribe(path, ITEM, () => this.refresh());
        this.subscribe(path, PROPERTIES, () => this.refresh());
    }

    subscribe(path, iface, callback) {
        const id = Gio.DBus.session.signal_subscribe(this.bus, iface, null, path,
            null, Gio.DBusSignalFlags.NONE, callback);
        this._subscriptions.push(id);
        return () => {
            if (this._subscriptions.includes(id)) {
                Gio.DBus.session.signal_unsubscribe(id);
                this._subscriptions.splice(this._subscriptions.indexOf(id), 1);
            }
        };
    }

    call(method, args, iface = ITEM, path = this.path, reply = '()') {
        return new Promise((resolve, reject) => {
            Gio.DBus.session.call(this.bus, path, iface, method, args,
                new GLib.VariantType(reply), Gio.DBusCallFlags.NO_AUTO_START,
                3000, this._cancel, (conn, result) => {
                    try {
                        resolve(conn.call_finish(result).recursiveUnpack());
                    } catch (error) {
                        reject(error);
                    }
                });
        });
    }

    // Several signals often describe the same frame of an animated icon.
    async refresh() {
        if (this._busy) {
            this._dirty = true;
            return;
        }
        this._busy = true;
        try {
            const [props] = await this.call('GetAll', new GLib.Variant('(s)', [ITEM]),
                PROPERTIES, this.path, '(a{sv})');
            if (!this._cancel.is_cancelled()) {
                this.props = props;
                this._update(this);
            }
        } catch (error) {
            if (error.matches?.(Gio.DBusError, Gio.DBusError.UNKNOWN_OBJECT))
                this._remove();
            else if (!this._cancel.is_cancelled())
                console.warn(`Tray Shelf: ${this.bus}${this.path}: ${error}`);
        } finally {
            this._busy = false;
            if (this._dirty && !this._cancel.is_cancelled()) {
                this._dirty = false;
                this.refresh();
            }
        }
    }

    destroy() {
        this._cancel.cancel();
        for (const id of this._subscriptions)
            Gio.DBus.session.signal_unsubscribe(id);
        this._subscriptions = [];
    }
}

export class Watcher {
    constructor(update, remove) {
        this._update = update;
        this._remove = remove;
        this._items = new Map();
        this._watches = new Map();
        this._object = Gio.DBusExportedObject.wrapJSObject(XML, this);
        this._object.export(Gio.DBus.session, '/StatusNotifierWatcher');
        this._owner = Gio.bus_own_name_on_connection(Gio.DBus.session, WATCHER,
            Gio.BusNameOwnerFlags.NONE, () => {
                this._object.emit_signal('StatusNotifierHostRegistered', null);
            }, () => console.warn('Tray Shelf: another tray owns the watcher'));
    }

    get RegisteredStatusNotifierItems() {
        return [...this._items.keys()];
    }

    get IsStatusNotifierHostRegistered() {
        return true;
    }

    get ProtocolVersion() {
        return 0;
    }

    RegisterStatusNotifierHost() {
        // This extension is itself a permanent host.
    }

    RegisterStatusNotifierItemAsync([service], invocation) {
        const {bus, path} = endpoint(service, invocation.get_sender());
        if (!service || !Gio.dbus_is_name(bus) || !GLib.Variant.is_object_path(path)) {
            invocation.return_dbus_error('org.freedesktop.DBus.Error.InvalidArgs',
                'Expected a bus name or an object path');
            return;
        }

        const registration = bus + path;
        if (!this._watches.has(registration)) {
            let key;
            const stop = () => {
                const watch = this._watches.get(registration);
                if (!watch)
                    return;
                Gio.bus_unwatch_name(watch);
                this._watches.delete(registration);
                const item = this._items.get(key);
                if (item) {
                    this._items.delete(key);
                    item.destroy();
                    this._remove(item);
                    this._notify('Unregistered', key);
                }
            };
            const watch = Gio.bus_watch_name_on_connection(Gio.DBus.session, bus,
                Gio.BusNameWatcherFlags.NONE, (_conn, _name, owner) => {
                    // A client may register both by name and by object path.
                    if (this._items.has(owner + path)) {
                        stop();
                        return;
                    }
                    key = owner + path;
                    const item = new Item(owner, path, this._update, stop);
                    this._items.set(key, item);
                    this._notify('Registered', key);
                    item.refresh();
                }, stop);
            this._watches.set(registration, watch);
        }
        invocation.return_value(null);
    }

    _notify(event, key) {
        this._object.emit_property_changed('RegisteredStatusNotifierItems',
            new GLib.Variant('as', this.RegisteredStatusNotifierItems));
        this._object.emit_signal('StatusNotifierItem' + event, new GLib.Variant('(s)', [key]));
    }

    destroy() {
        for (const id of this._watches.values())
            Gio.bus_unwatch_name(id);
        this._watches.clear();
        for (const item of this._items.values())
            item.destroy();
        this._items.clear();
        this._object.emit_signal('StatusNotifierHostUnregistered', null);
        Gio.bus_unown_name(this._owner);
        this._object.unexport();
    }
}
