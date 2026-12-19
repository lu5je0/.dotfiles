// Run under dbus-run-session so this test cannot register with a desktop tray.
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';

const dir = GLib.getenv('EXTENSION_DIR');
const {Watcher} = await import(dir
    ? Gio.File.new_for_path(dir).get_child('watcher.js').get_uri()
    : '../tray-shelf@lu5je0/watcher.js');

function check(condition, message) {
    if (!condition)
        throw new Error(message);
}

async function until(predicate) {
    for (let i = 0; i < 200; i++) {
        if (predicate())
            return;
        await new Promise(resolve => GLib.timeout_add_once(GLib.PRIORITY_DEFAULT, 10, resolve));
    }
    throw new Error(`Timed out waiting for ${predicate}`);
}

const client = Gio.DBusConnection.new_for_address_sync(GLib.getenv('DBUS_SESSION_BUS_ADDRESS'),
    Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION,
    null, null);
const api = {
    Id: 'Example',
    Status: 'Active',
    Activate(x, y) {
        this.coords = [x, y];
    },
};
const object = Gio.DBusExportedObject.wrapJSObject(`<node>
    <interface name="org.kde.StatusNotifierItem">
        <property name="Id" type="s" access="read"/>
        <property name="Status" type="s" access="read"/>
        <method name="Activate"><arg type="i"/><arg type="i"/></method>
        <signal name="NewStatus"><arg type="s"/></signal>
    </interface>
</node>`, api);
object.export(client, '/StatusNotifierItem');

function register(name) {
    return new Promise((resolve, reject) => {
        client.call('org.kde.StatusNotifierWatcher', '/StatusNotifierWatcher',
            'org.kde.StatusNotifierWatcher', 'RegisterStatusNotifierItem',
            new GLib.Variant('(s)', [name]), null, Gio.DBusCallFlags.NONE, 2000, null,
            (conn, result) => {
                try {
                    resolve(conn.call_finish(result));
                } catch (error) {
                    reject(error);
                }
            });
    });
}

let current;
let removed;
const watcher = new Watcher(item => (current = item), item => (removed = item));
try {
    await register('/StatusNotifierItem');
    await until(() => current?.props.Id === 'Example');
    await register(client.get_unique_name());
    check(watcher.RegisteredStatusNotifierItems.length === 1, 'duplicate registration');
    check(watcher.RegisteredStatusNotifierItems[0] === client.get_unique_name() + '/StatusNotifierItem',
        'unexpected registered item address');
    await current.call('Activate', new GLib.Variant('(ii)', [4, 5]));
    check(api.coords.join(',') === '4,5', 'activation did not reach client');
    api.Status = 'Passive';
    object.emit_signal('NewStatus', new GLib.Variant('(s)', ['Passive']));
    await until(() => current.props.Status === 'Passive');
    object.unexport();
    client.close_sync(null);
    await until(() => removed === current);
    check(watcher.RegisteredStatusNotifierItems.length === 0, 'stale item after disconnect');
} finally {
    watcher.destroy();
}
