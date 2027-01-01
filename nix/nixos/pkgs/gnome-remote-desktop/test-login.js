// Stub only the desktop services. GRD, CredSSP, PAM and handover run normally.
const {Gio, GLib} = imports.gi;
const bus = Gio.DBus.session;
const objects = [];

function expose(path, iface, members, implementation) {
    const xml = `<node><interface name="${iface}">${members}</interface></node>`;
    const obj = Gio.DBusExportedObject.wrapJSObject(xml, implementation);
    obj.export(bus, path);
    objects.push(obj);
}

expose('/org/gnome/DisplayManager/Displays', 'org.freedesktop.DBus.ObjectManager',
    '<method name="GetManagedObjects"><arg type="a{oa{sa{sv}}}" direction="out"/></method>',
    {GetManagedObjects() { return {}; }});
expose('/org/gnome/DisplayManager/RemoteDisplayFactory', 'org.gnome.DisplayManager.RemoteDisplayFactory',
    '<method name="CreateRemoteDisplay"><arg type="a{sv}" direction="in"/></method>', {
        CreateRemoteDisplay(props) {
            GLib.file_set_contents('gdm', props['preauthenticated-user'].deepUnpack());
        },
    });

const session = '/org/freedesktop/login1/session/t42';
function locked() {
    return GLib.file_test('locked', GLib.FileTest.EXISTS);
}
expose(session, 'org.freedesktop.login1.Session',
    '<property name="LockedHint" type="b" access="read"/>',
    {get LockedHint() { return locked(); }});
expose('/org/freedesktop/login1', 'org.freedesktop.login1.Manager',
    '<method name="GetSession"><arg type="s" direction="in"/><arg type="o" direction="out"/></method>' +
    '<method name="UnlockSession"><arg type="s" direction="in"/></method>', {
        GetSession(id) {
            if (id !== 't42')
                throw new Error('Unexpected session');
            return session;
        },
        UnlockSession(id) {
            GLib.file_set_contents('unlock', id);
            GLib.timeout_add(GLib.PRIORITY_DEFAULT, 250, () => {
                if (!GLib.file_test('deny', GLib.FileTest.EXISTS))
                    GLib.unlink('locked');
                return GLib.SOURCE_REMOVE;
            });
        },
    });
expose('/org/gnome/Mutter/RemoteDesktop', 'org.gnome.Mutter.RemoteDesktop',
    '<method name="CreateSession"><arg type="o" direction="out"/></method>', {
        CreateSessionAsync() {
            // The test ends at the request to start sharing.
            GLib.file_set_contents('mutter', locked() ? 'early' : 'ready');
        },
    });
for (const name of ['org.gnome.DisplayManager', 'org.gnome.Mutter.ScreenCast',
    'org.gnome.Mutter.RemoteDesktop', 'org.freedesktop.login1'])
    Gio.bus_own_name_on_connection(bus, name, Gio.BusNameOwnerFlags.NONE, null, null);
new GLib.MainLoop(null, false).run();
