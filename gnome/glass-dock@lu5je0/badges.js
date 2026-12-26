import Gio from 'gi://Gio';
import St from 'gi://St';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import {tileMetrics} from './model.js';

export function indicator() {
    const area = new St.DrawingArea();
    area.connect('repaint', actor => {
        const cr = actor.get_context();
        const [width, height] = actor.get_surface_size();
        const radius = actor.diameter / 2;
        cr.setSourceRGBA(0, 0, 0, 1);
        cr.arc(width / 2, height / 2, radius, 0, 2 * Math.PI);
        cr.fill();
        cr.$dispose();
    });
    return area;
}

// Keep the antialiased edge inside the drawing area at fractional scale.
// On 1×, centre the circle on a pixel so a four-point dot stays round.
export function placeIndicator(area, frame, span) {
    const {dot, outer} = tileMetrics(frame);
    const lowRes = frame.scale === 1;
    const pad = lowRes ? (dot % 2 === 0 ? 1 : 0) : 2;
    const extent = dot + pad;
    const center = Math.floor(span / 2);
    const mid = lowRes ? Math.floor(center - extent / 2) : center - extent / 2;
    const cross = lowRes ? Math.floor(outer) - (frame.sign === 1 ? pad : 0) : outer - pad / 2;
    area.diameter = dot;
    area.set_size(extent, extent);
    area.set_position(frame.vertical ? cross : mid, frame.vertical ? mid : cross);
}

// Prefer explicit launcher counts. GNOME sources provide a fallback for
// apps without that protocol. Never retain notification contents.
export class Badges {
    constructor(update) {
        this.update = update;
        this.sources = new Map();
        this.senders = new Map();
        this.counts = new Map();
        const tray = Main.messageTray;
        this.added = tray.connect('source-added', (_tray, source) => this.watch(source));
        this.removed = tray.connect('source-removed', (_tray, source) => this.forget(source));
        for (const source of tray.getSources())
            this.watch(source);
        this.readCounts();

        this.bus = Gio.DBus.session;
        this.signal = this.bus.signal_subscribe(null, 'com.canonical.Unity.LauncherEntry', 'Update',
            null, null, Gio.DBusSignalFlags.NONE, (_bus, sender, _path, _iface, _signal, params) => {
                if (sender && params.get_type_string() === '(sa{sv})')
                    this.receive(sender, ...params.deepUnpack());
            });
        this.name = this.bus.own_name('com.canonical.Unity', Gio.BusNameOwnerFlags.DO_NOT_QUEUE,
            null, null);
    }

    watch(source) {
        if (this.sources.has(source))
            return;
        this.sources.set(source, source.connect('notify::count', () => this.readCounts()));
        this.readCounts();
    }

    forget(source) {
        const id = this.sources.get(source);
        if (id)
            source.disconnect(id);
        this.sources.delete(source);
        this.readCounts();
    }

    receive(sender, uri, props) {
        if (!uri.startsWith('application://') || (!props.count && !props['count-visible']))
            return;
        const id = uri.slice('application://'.length);
        if (!id || !id.endsWith('.desktop') || id.includes('/'))
            return;
        let entry = this.senders.get(sender);
        if (!entry) {
            const watch = Gio.bus_watch_name_on_connection(this.bus, sender,
                Gio.BusNameWatcherFlags.NONE, null, () => {
                    this.senders.delete(sender);
                    Gio.bus_unwatch_name(watch);
                    this.readCounts();
                });
            entry = {watch, apps: new Map()};
            this.senders.set(sender, entry);
        }
        const state = entry.apps.get(id) ?? {visible: true, count: 0};
        const count = props.count?.unpack();
        if (Number.isSafeInteger(count))
            state.count = Math.max(0, count);
        const visible = props['count-visible']?.unpack();
        if (typeof visible === 'boolean')
            state.visible = visible;
        entry.apps.set(id, state);
        this.readCounts();
    }

    readCounts() {
        const next = new Map();
        for (const source of this.sources.keys()) {
            const id = (source.app ?? source._app)?.get_id?.();
            if (!id)
                continue;
            const count = source.notifications.filter(n => !n.resident || !n.acknowledged).length;
            next.set(id, (next.get(id) ?? 0) + count);
        }
        for (const {apps} of this.senders.values()) {
            for (const [id, state] of apps) {
                if (state.visible && state.count > 0)
                    next.set(id, state.count);
            }
        }
        const old = this.counts;
        this.counts = next;
        for (const id of new Set([...old.keys(), ...next.keys()])) {
            if (old.get(id) !== next.get(id))
                this.update(id, next.get(id) ?? 0);
        }
    }

    destroy() {
        Main.messageTray.disconnect(this.added);
        Main.messageTray.disconnect(this.removed);
        for (const [source, id] of this.sources)
            source.disconnect(id);
        this.bus.signal_unsubscribe(this.signal);
        this.bus.unown_name(this.name);
        for (const {watch} of this.senders.values())
            Gio.bus_unwatch_name(watch);
        this.sources.clear();
        this.senders.clear();
    }
}
