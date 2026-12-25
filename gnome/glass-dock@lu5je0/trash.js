import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Meta from 'gi://Meta';
import Shell from 'gi://Shell';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';

const TYPE = Meta.SelectionType.SELECTION_DND;
const MIME = 'text/uri-list';
const LIMIT = 256 * 1024;

function localFiles(bytes) {
    if (!bytes.length || bytes.length > LIMIT || bytes.includes(0))
        return [];
    const text = new TextDecoder('utf-8', {fatal: true}).decode(bytes);
    const files = new Set();
    const home = GLib.get_home_dir();
    for (const uri of GLib.uri_list_extract_uris(text)) {
        if (!uri.startsWith('file:///'))
            return [];
        const [path] = GLib.filename_from_uri(uri);
        const canonical = GLib.canonicalize_filename(path, null);
        if (canonical === '/' || canonical === home || home.startsWith(canonical + '/'))
            return [];
        files.add(Gio.File.new_for_path(canonical).get_uri());
    }
    return [...files];
}

// Mutter clears the Wayland selection before dnd-leave. Read only when
// the pointer reaches the trash, then require a release over the same tile.
function readFiles(selection, cancel) {
    const stream = Gio.MemoryOutputStream.new_resizable();
    return new Promise((resolve, reject) => {
        selection.transfer_async(TYPE, MIME, LIMIT + 1, stream, cancel, (source, result) => {
            try {
                source.transfer_finish(result);
                stream.close(null);
                resolve(localFiles(stream.steal_as_bytes().get_data()));
            } catch (e) {
                reject(e);
            }
        });
    });
}

export class TrashDrop {
    constructor(owner) {
        this.owner = owner;
        this.dnd = global.backend.get_dnd();
        this.selection = global.display.get_selection();
        this.enter = this.dnd.connect('dnd-enter', () => this.begin());
    }

    get active() {
        return !!this.motion;
    }

    begin() {
        this.reset();
        const types = this.selection.get_mimetypes(TYPE) ?? [];
        if (!types.includes(MIME) || !this.owner.settings.get_boolean('show-folders'))
            return;
        // A browser link or a text selection can also advertise a URI list.
        const win = global.display.focus_window;
        const app = win && Shell.WindowTracker.get_default().get_window_app(win);
        const desktop = types.includes('x-special/ding-icon-list') && win?.get_wm_class() === 'com.desktop.ding';
        if (!desktop && app?.get_id() !== 'org.gnome.Nautilus.desktop')
            return;
        this.motion = this.dnd.connect('dnd-position-change', (_dnd, x, y) => this.move(x, y));
        this.leave = this.dnd.connect('dnd-leave', () => this.finish());
        this.owner.updateVisibility();
    }

    hit(x, y) {
        if (this.owner.disposed || this.owner.inOverview)
            return null;
        const actor = global.stage.get_actor_at_pos(Clutter.PickMode.REACTIVE, x, y);
        if (!actor)
            return null;
        for (const view of this.owner.views.values()) {
            const tile = view.tiles.get('#trash');
            if (view.shown && !view.monitor.inFullscreen && tile?.button.mapped && tile.button.contains(actor))
                return tile;
        }
        return null;
    }

    move(x, y) {
        const tile = this.hit(x, y);
        if (tile === this.target)
            return;
        this.clearTarget();
        if (!tile)
            return;
        this.target = tile;
        this.destroyId = tile.button.connect('destroy', () => this.clearTarget());
        const cancel = this.cancel = new Gio.Cancellable();
        this.files = readFiles(this.selection, cancel).then(files => {
            if (cancel.is_cancelled() || !files.length)
                return null;
            if (this.cancel === cancel)
                tile.button.style = 'border-radius: 12px; background-color: rgba(77,161,255,0.50);';
            return files;
        }).catch(e => {
            if (!cancel.is_cancelled())
                console.warn('Glass Dock could not read the file list', e.message);
            return null;
        });
    }

    async finish() {
        const event = Clutter.get_current_event();
        const drop = this.target && event?.type() === Clutter.EventType.BUTTON_RELEASE &&
            event.get_button() === 1 && this.hit(...event.get_coords()) === this.target;
        // The final motion and release can arrive in the same frame.
        const pending = drop ? this.files : null;
        if (drop)
            this.cancel = null;
        this.reset();
        if (!pending)
            return;
        const files = await pending;
        if (!files || this.owner.disposed)
            return;
        // Keep Nautilus undo history. Never fall back to permanent deletion.
        try {
            await Gio.DBus.session.call('org.gnome.Nautilus', '/org/gnome/Nautilus/FileOperations2',
                'org.gnome.Nautilus.FileOperations2', 'TrashURIs',
                new GLib.Variant('(asa{sv})', [files, {}]), null, Gio.DBusCallFlags.NONE, -1, null);
        } catch (e) {
            Main.notifyError('无法移到废纸篓', e.message);
        }
    }

    clearTarget() {
        if (!this.target)
            return;
        this.target.button.disconnect(this.destroyId);
        this.target.button.style = null;
        this.target = null;
        this.cancel?.cancel();
        this.cancel = null;
        this.files = null;
    }

    reset() {
        if (!this.motion)
            return;
        this.dnd.disconnect(this.motion);
        this.dnd.disconnect(this.leave);
        this.motion = 0;
        this.clearTarget();
        if (!this.owner.disposed)
            this.owner.updateVisibility();
    }

    destroy() {
        this.dnd.disconnect(this.enter);
        this.reset();
    }
}
