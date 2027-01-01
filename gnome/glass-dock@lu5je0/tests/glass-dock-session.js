import Clutter from 'gi://Clutter';
import GdkPixbuf from 'gi://GdkPixbuf';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import GObject from 'gi://GObject';
import Shell from 'gi://Shell';
import St from 'gi://St';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';

const sleep = ms => new Promise(resolve => GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
    resolve();
    return GLib.SOURCE_REMOVE;
}));

function check(ok, message) {
    if (!ok)
        throw new Error(message);
    console.log('Glass test passed', message);
}

// Observe the input of the horizontal filter, not the composited Dock.
const PaintCounter = GObject.registerClass(class PaintCounter extends Clutter.Effect {
    vfunc_paint(node) {
        this.paints++;
        node.add_child(Clutter.ActorNode.new(this.get_actor(), -1));
    }
});

async function redChannel() {
    const stream = Gio.MemoryOutputStream.new_resizable();
    await new Shell.Screenshot().screenshot(false, stream);
    stream.close(null);
    const input = Gio.MemoryInputStream.new_from_bytes(stream.steal_as_bytes());
    const image = GdkPixbuf.Pixbuf.new_from_stream(input, null);
    const pixels = image.get_pixels();
    return (x, y) => pixels[image.rowstride * y + image.n_channels * x];
}

export default class GlassTest extends Extension {
    enable() {
        const home = GLib.getenv('GLASS_TEST_HOME');
        if (!home || home !== GLib.get_home_dir())
            throw new Error('Use the isolated glass-dock-session.sh');
        // Changing another extension can temporarily unload later extensions.
        if (this.started)
            return;
        this.started = true;
        this.run().then(() => GLib.file_set_contents(home + '/result', 'PASS'), error => {
            logError(error);
            GLib.file_set_contents(home + '/result', 'FAIL');
        });
    }

    disable() {}

    async run() {
        await sleep(1600);
        Main.overview.hide();
        await sleep(790);
        const uuid = 'glass-dock@lu5je0';
        const owner = Main.extensionManager.lookup(uuid).stateObj;
        const dock = owner.primary;
        const id = 'org.example.Lens.desktop';
        const tile = dock.tiles.get(id);
        const texture = tile.icon;
        const monitor = Main.layoutManager.primaryMonitor;
        const area = Main.layoutManager.getWorkAreaForMonitor(monitor.index);
        check(dock.shown && tile.button.mapped && !owner.dash.visible, 'one visible Dock');
        check(monitor.width - area.width === 60, 'right Dock reserves 60 pixels');
        const {x, y, width, height} = dock.g;
        const plate = new St.Widget({x, y, width, height, style: 'background-color: black;'});
        const stripe = new St.Widget({x: x + 12, y, width: 6, height, style: 'background-color: white;'});
        global.window_group.insert_child_above(plate, Main.layoutManager._backgroundGroup);
        const cards = new St.Widget({layout_manager: new Clutter.FixedLayout()});
        global.window_group.insert_child_above(cards, plate);
        cards.add_child(stripe);
        const sample = async () => (await redChannel())(x + 2, Math.round(y + height * 0.5));
        await sleep(185);
        const bent = await sample();
        stripe.x = x + 22;
        await sleep(185);
        const plain = await sample();
        check(bent > plain + 66, 'lens refracts a moving stripe on the live desktop');
        stripe.x = x - 200;
        await sleep(135);
        // The reference keeps the long sides neutral on a uniform surface.
        // Compare the two ends before any icon, dot or divider can cover them.
        const centerX = x + Math.floor(width / 2);
        const black = await redChannel();
        const end = black(centerX, y);
        check(end > 95 && Math.abs(end - black(centerX, y + height - 1)) <= 3 &&
            end > black(centerX, y + 3) + 45, 'symmetric highlights fade towards the centre');
        const sideY = y + Math.floor(height / 2);
        check(Math.abs(black(x, sideY) - 38) <= 2 && Math.abs(black(x + width - 1, sideY) - 38) <= 2,
            `neutral dark glass at both sides (${black(x, sideY)}, ${black(x + width - 1, sideY)})`);
        check(Math.abs(await sample() - plain) < 16, 'a nested layer leaves no stale stripe');
        stripe.x = x + 12;
        await sleep(135);
        check(Math.abs(await sample() - bent) < 16, 'a nested layer can move back under the glass');
        dock.settings.set_boolean('refraction', false);
        stripe.x = x + 12;
        await sleep(200);
        check(Math.abs(await sample() - plain) < 16, 'optical displacement can be switched off');
        cards.destroy();
        const divider = y + Math.floor(dock.g.dividers[0].center);
        const mid = x + Math.round(width / 2);
        let previous = -100;
        for (const background of ['black', '#666666', 'white']) {
            plate.style = 'background-color: ' + background + ';';
            await sleep(210);
            const channel = await redChannel();
            const side = channel(mid, divider - 1);
            const bar = channel(mid, divider);
            check(side > previous + 50, 'static layer updates the glass when its content changes');
            previous = side;
            check(Math.abs(side - channel(mid, divider + 1)) <= 2 &&
                Math.abs(bar - Math.max(0, side - 57)) <= 2,
            `one-pixel divider on ${background} glass (${side} to ${bar})`);
        }
        dock.settings.set_boolean('refraction', true);
        plate.style = 'background-color: #1f2e3d;';
        const panel = new St.Widget({x: x - 10, y, width: 21, height, style: 'background-color: #fafafa;'});
        global.window_group.insert_child_above(panel, plate);
        await sleep(200);
        const edge = await redChannel();
        check(Math.abs(edge(x + width - 3, sideY) - 55) <= 3,
            'blue-grey glass matches the reference tint');
        check(edge(x + 7, sideY) > 150 && edge(x + 7, sideY) > edge(x + 3, sideY) + 60,
            'a window overlapping by 11 points produces a narrow bright band');
        check(edge(x - 1, sideY) < 225 && edge(x - 2, sideY) >= 247,
            'the outline fades within one pixel without a broad drop shadow');
        const shine = [edge(x + 8, sideY)];
        for (const offset of [0.25, 0.5, 0.75, 1]) {
            dock.root.translation_x = offset;
            await sleep(90);
            shine.push((await redChannel())(x + 8, sideY));
        }
        check(shine.every((value, i) => !i || value < shine[i - 1]),
            `refraction tracks fractional slide positions (${shine.join(', ')})`);
        panel.destroy();
        const screenEdge = monitor.x + monitor.width;
        const neighbour = new St.Widget({x: screenEdge, y, width: 100, height, style: 'background-color: white;'});
        global.window_group.insert_child_above(neighbour, plate);
        plate.width += dock.g.margin;
        dock.root.translation_x = width + dock.g.margin - 14;
        await sleep(160);
        const duringSlide = await redChannel();
        check(duringSlide(screenEdge - 6, y + 45) < 65 && duringSlide(screenEdge + 4, y + 45) > 245,
            'a sliding Dock neither samples nor paints across the monitor boundary');
        dock.root.translation_x = 0;
        neighbour.destroy();
        plate.destroy();

        const seat = global.stage.get_context().get_backend().get_default_seat();
        const pointer = seat.create_virtual_device(Clutter.InputDeviceType.POINTER_DEVICE);
        const move = (a, b) => pointer.notify_absolute_motion(GLib.get_monotonic_time(), a, b);
        const pointAt = button => {
            const [a, b] = button.get_transformed_position();
            move(Math.round(a + button.width / 2), Math.round(b + button.height / 2));
        };
        const press = (down, button = 1) => pointer.notify_button(GLib.get_monotonic_time(), button,
            down ? Clutter.ButtonState.PRESSED : Clutter.ButtonState.RELEASED);
        pointAt(tile.button);
        await sleep(385);
        check(tile.button.hover && dock.tip.visible && tile.icon.scale_x === 1, 'hover label at natural size');
        press(true);
        await sleep(110);
        check(tile.dim.get_enabled() && !dock.tip.visible, 'press darkens icon');
        const frames = [];
        const signal = global.stage.connect('before-paint', () => frames.push({
            pending: dock.cursor.blocked, cursor: global.backend.emit('override-cursor'),
            distance: -tile.icon.translation_x,
        }));
        press(false);
        await sleep(365);
        check(tile.timeline && tile.icon.translation_x < -11.8 && tile.icon.translation_y === 0,
            'launch rises towards the desktop');
        check(dock.cursor.blocked && dock.cursor.tracker.get_startup_sequences().length > 0,
            'startup notification stays active while its global wait cursor is blocked');
        await sleep(720);
        check(tile.icon.translation_x < -11.5, 'slow launch continues bouncing');
        await sleep(1770);
        global.stage.disconnect(signal);
        check(frames.filter(f => f.pending).length > 10 && frames.every(f =>
            f.cursor !== Clutter.CursorType.WAIT && f.distance >= 0 && f.distance <= 13.01),
        'no spinner or overshoot on painted frames');
        check(!dock.cursor.blocked && tile.dot.visible && !tile.timeline && tile.icon.translation_x === 0,
            'map restores cursor handler and finishes the last arc');
        check(tile.dot.diameter === 4 && tile.dot.width === 5 && tile.dot.x === dock.g.depth - 8,
            'four point running dot has space for antialiasing at the outer edge');
        const [dx, dy] = tile.dot.get_transformed_position().map(Math.round);
        const red = await redChannel();
        const bg = red(dx + 2, dy - 1);
        check(bg > 20 && red(dx + 2, dy + 2) < 5 && red(dx + 2, dy) < bg * 0.7 &&
            [0, 4].every(i => [0, 4].every(j => red(dx + i, dy + j) > bg * 0.9)),
        'painted running dot has a solid core and four rounded, antialiased corners');
        const notify = (method, params) => Gio.DBus.session.call('org.gtk.Notifications',
            '/org/gtk/Notifications', 'org.gtk.Notifications', method, params, null,
            Gio.DBusCallFlags.NONE, -1, null);
        notify('AddNotification', new GLib.Variant('(ssa{sv})', ['org.example.Lens', 'test',
            {title: new GLib.Variant('s', 'Glass test')}]));
        await sleep(300);
        check(tile.badge?.visible && tile.badge.child.text === '1' && tile.badge.width === 16,
            'GTK notification creates a 16 point badge');
        const sender = Gio.DBusConnection.new_for_address_sync(GLib.getenv('DBUS_SESSION_BUS_ADDRESS'),
            Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION,
            null, null);
        const update = props => sender.emit_signal(null, '/org/example/Lens',
            'com.canonical.Unity.LauncherEntry', 'Update',
            new GLib.Variant('(sa{sv})', ['application://' + id, props]));
        update({count: new GLib.Variant('x', 125), 'count-visible': new GLib.Variant('b', true)});
        await sleep(150);
        check(tile.badge.child.text === '99+' && tile.badge.width > tile.badge.height,
            'launcher count takes precedence and expands to the left');
        update({'count-visible': new GLib.Variant('b', false)});
        await sleep(120);
        check(tile.badge.child.text === '1', 'hidden launcher count falls back to GTK');
        update({'count-visible': new GLib.Variant('b', true)});
        await sleep(120);
        check(tile.badge.child.text === '99+', 'partial updates retain the launcher count');
        sender.close_sync(null);
        await sleep(150);
        check(tile.badge.child.text === '1', 'closing a launcher removes its badge');
        notify('RemoveNotification', new GLib.Variant('(ss)', ['org.example.Lens', 'test']));
        await sleep(200);
        check(!tile.badge.visible && tile.button.accessible_name === tile.label,
            'clearing notifications clears the badge and restores accessibility');
        const win = tile.app.get_windows()[0];
        const windowActor = win.get_compositor_private();
        const targetsIcon = (w, view) => {
            const [set, rect] = w.get_icon_geometry();
            const button = view.tiles.get(id).button;
            const [left, top] = button.get_transformed_position();
            const [width, height] = button.get_transformed_size();
            return set && rect.x === Math.round(left) && rect.y === Math.round(top) &&
                rect.width === Math.round(width) && rect.height === Math.round(height);
        };
        const backdrop = dock.glass.backdrop;
        const counter = new PaintCounter();
        counter.paints = 0;
        backdrop.actor.add_effect(counter);
        const original = win.get_frame_rect();
        win.move_frame(false, 120, 200);
        await sleep(350);
        const settled = counter.paints;
        for (let i = 0; i < 10; i++) {
            win.move_frame(false, 140 + 15 * i, 210 + 5 * i);
            await sleep(35);
        }
        check(settled > 0 && counter.paints === settled, 'moving a distant window reuses the filtered glass');
        windowActor.queue_redraw();
        await sleep(140);
        check(counter.paints === settled, 'a distant content update leaves the glass cached');
        const buffer = win.get_buffer_rect();
        const boundary = x - 24 - (buffer.x + buffer.width - win.get_frame_rect().x);
        let allocated = true;
        const observe = global.stage.connect('before-paint', () => {
            const layer = backdrop.layers.get(windowActor);
            if (layer && !layer.has_allocation())
                allocated = false;
        });
        for (const delta of [-2, 0, 1, 0, -1, 2, -2, 0, 1, -1]) {
            win.move_frame(true, boundary + delta, y - 40);
            await sleep(36);
        }
        global.stage.disconnect(observe);
        check(allocated && counter.paints > settled, 'crossing the shadow margin allocates clones before paint');
        win.move_frame(false, x - original.width + 65, y - 40);
        await sleep(230);
        check(backdrop.layers.get(windowActor),
            'a window reaching the glass resumes live sampling');
        const entered = counter.paints;
        windowActor.queue_redraw();
        await sleep(140);
        check(counter.paints > entered, 'content updates under the glass repaint without a window move');
        win.move_frame(false, original.x, original.y);
        await sleep(220);
        check(!backdrop.layers.get(windowActor), 'a window leaving the glass releases its clone');
        windowActor.translation_x = x - original.x - original.width / 2;
        await sleep(150);
        check(backdrop.layers.get(windowActor), 'a compositor transform can enter the glass without moving the frame');
        windowActor.translation_x = 0;
        await sleep(150);
        check(!backdrop.layers.get(windowActor), 'ending a compositor transform releases its clone');
        backdrop.actor.remove_effect(counter);
        const animation = {};
        const capture = global.stage.connect('before-paint', () => {
            const direction = win.minimized ? 'to' : 'from';
            if (animation[direction])
                return;
            const transitions = ['x', 'y', 'scale-x', 'scale-y'].map(prop => windowActor.get_transition(prop));
            if (!transitions.every(Boolean))
                return;
            const [left, top, sx, sy] = transitions.map(t => win.minimized
                ? t.get_interval().peek_final_value() : t.get_interval().peek_initial_value());
            animation[direction] = {
                left, top, width: Math.round(sx * windowActor.width), height: Math.round(sy * windowActor.height),
                easing: transitions.every(t => t.get_duration() === 400 &&
                    t.get_progress_mode() === Clutter.AnimationMode.EASE_OUT_EXPO),
            };
        });
        win.minimize();
        await sleep(420);
        pointAt(tile.button);
        await sleep(100);
        press(true);
        await sleep(70);
        press(false);
        await sleep(300);
        global.stage.disconnect(capture);
        const [hasTarget, target] = win.get_icon_geometry();
        check(hasTarget && targetsIcon(win, dock) && [animation.to, animation.from].every(p => p?.easing &&
            p.left === target.x && p.top === target.y && p.width === target.width && p.height === target.height),
        'native minimize and restore match Dash to Dock timing and button bounds ' + JSON.stringify(animation));
        check(!win.minimized && global.display.focus_window === win && !tile.timeline,
            'click restores the running app without relaunching it');
        const launcher = dock.tiles.get('#applications');
        check(launcher.button.mapped && [...dock.tiles.values()].at(-1) === launcher, 'always show the launcher last');
        const [gridX, gridY] = launcher.button.get_transformed_position().map(Math.round);
        const grid = await redChannel();
        const lit = [];
        for (let i = 0; i < launcher.button.width; i++) {
            if (grid(gridX + i, gridY + Math.floor(launcher.button.height / 2)) > 180)
                lit.push(i);
        }
        check(Math.abs(lit.at(-1) - lit[0] + 1 - 26) <= 1, 'nine-dot artwork spans 26 points at size 40');
        move(gridX + 27, gridY - 2);
        await sleep(110);
        check(dock.tiles.get('#trash').button.hover && !launcher.button.hover,
            'the launcher leaves the adjacent trash hit target intact');
        const click = async (actor, button = 1) => {
            pointAt(actor);
            await sleep(110);
            press(true, button);
            await sleep(85);
            press(false, button);
            await sleep(380);
        };
        const openSettingsMenu = async (index, offset = 0) => {
            const g = dock.g;
            const along = Math.floor(g.dividers[index].center) + offset;
            const cross = Math.round(g.depth / 2);
            move(g.x + (g.vertical ? cross : along), g.y + (g.vertical ? along : cross));
            await sleep(110);
            press(true, 3);
            await sleep(85);
            press(false, 3);
            await sleep(380);
            const actions = dock.menu?._getMenuItems() ?? [];
            check(dock.menu?.isOpen && dock.menu.sourceActor === dock.dividers[index] &&
                actions.length === 1 && actions[0].label.text === '拓展坞设置',
            `only Dock settings at divider ${index} on ${dock.position} with offset ${offset}`);
            return actions[0];
        };
        for (const item of [launcher, dock.tiles.get('#downloads'), dock.tiles.get('#trash')]) {
            await click(item.button, 3);
            check(!dock.menu?.isOpen, 'no settings on secondary click for ' + item.id);
        }
        const appMenu = async item => {
            await click(item.button, 3);
            const {menu} = item.dock;
            check(menu?.isOpen && menu.sourceActor === item.button &&
                !menu._getMenuItems().some(entry => entry.label?.text === '拓展坞设置'),
            'app menu omits Dock settings on ' + item.dock.position);
            return menu;
        };
        const menu = await appMenu(tile);
        check(menu._quitItem.mapped && menu._toggleFavoriteItem.mapped &&
            menu._windowSection._getMenuItems()[0].label.text === win.title,
        'running app offers quit, favorites and its single window');
        const [extra] = menu._actionSection._getMenuItems();
        check(extra.mapped && extra.label.text === 'Open another Lens', 'desktop action appears in the menu');
        await click(extra);
        for (let i = 0; i < 40 && tile.app.get_n_windows() < 2; i++)
            await sleep(100);
        const second = tile.app.get_windows().find(w => w !== win);
        check(second && !menu.isOpen, 'desktop action opens a second window');
        check(targetsIcon(second, dock), 'a second window gets its running app icon');
        win.minimize();
        await sleep(400);
        await appMenu(tile);
        const windows = menu._windowSection._getMenuItems();
        check(windows.length === 2, 'app menu lists both windows including the minimized one');
        await click(windows.find(item => item.label.text === win.title));
        check(!win.minimized && global.display.focus_window === win, 'menu activates the selected window');
        second.delete(global.get_current_time());
        await sleep(420);
        await appMenu(tile);
        const unpin = menu._toggleFavoriteItem.label.text;
        await click(menu._toggleFavoriteItem);
        check(!owner.favorites.isFavorite(id) && tile.button.mapped, 'unpin keeps the running app in the Dock');
        check(dock.dividers.length === 2, 'running and folder groups have separate divider targets');
        for (const i of [0, 1]) {
            await openSettingsMenu(i);
            dock.menu.close();
            await sleep(300);
        }
        const pinMenu = await appMenu(tile);
        check(pinMenu._toggleFavoriteItem.label.text !== unpin, 'favorite action updates after unpinning');
        await click(pinMenu._toggleFavoriteItem);
        check(owner.favorites.isFavorite(id), 'pin adds the app back to favorites');
        check(dock.dividers.length === 1, 'pinning the last running app removes the extra target');
        dock.settings.set_int('icon-size', 54);
        await sleep(350);
        check(dock.g.size === 54 && dock.g.reserve === 79, 'icon size changes update the work area');
        dock.settings.reset('icon-size');
        dock.settings.set_string('position', 'bottom');
        await sleep(500);
        check(dock.position === 'bottom' && dock.g.size === 40, 'move to bottom and restore default size');
        await openSettingsMenu(0, 5);
        dock.menu.close();
        await sleep(300);
        const bottomMenu = await appMenu(tile);
        check(bottomMenu !== pinMenu && bottomMenu._windowSection._getMenuItems().length === 1,
            'moving the Dock rebuilds the menu with only the remaining window');
        bottomMenu.close();
        await sleep(300);
        await click(launcher.button);
        await sleep(540);
        check(Main.overview.visible && Main.overview.dash.showAppsButton.checked && !dock.root.visible,
            'launcher opens the application grid');
        Main.overview.hide();
        await sleep(850);
        move(500, 266);
        dock.settings.set_string('position', 'right');
        dock.settings.set_boolean('magnification', true);
        await sleep(550);
        pointAt(tile.button);
        await sleep(350);
        check(tile.icon.scale_x > 1.6, 'optional magnification');
        check(dock.glass.distance > 0 &&
            dock.glass.bounds.height === dock.g.height + 2 * dock.glass.distance,
        'the glass expands with the magnified icons');
        move(500, 266);
        await sleep(290);
        check(tile.icon.scale_x === 1, 'magnification resets on leave');
        check(!dock.glass.distance && dock.glass.bounds.height === dock.g.height,
            'the lens returns to its initial height');
        Main.overview.show();
        await sleep(840);
        check(!dock.root.visible && !owner.dash.visible, 'both Docks hidden in Overview');
        const edgeTarget = global.stage.get_actor_at_pos(Clutter.PickMode.ALL,
            monitor.x + monitor.width - 12, monitor.y + monitor.height / 2);
        check(Main.layoutManager.overviewGroup.contains(edgeTarget) &&
            Main.layoutManager.getWorkAreaForMonitor(monitor.index).width === area.width,
        'right edge accepts overview drops while the Dock keeps its strut');
        Main.overview.hide();
        await sleep(800);
        check(dock.root.visible && dock.root.opacity === 255, 'Dock restored after Overview');
        win.make_fullscreen();
        await sleep(730);
        check(!dock.root.visible, 'fullscreen hides the Dock');
        win.unmake_fullscreen();
        await sleep(760);
        check(dock.root.visible, 'exit fullscreen restores the Dock');
        win.maximize();
        await sleep(520);
        for (const side of ['bottom', 'left', 'right']) {
            dock.settings.set_string('position', side);
            dock.settings.set_int('icon-size', side === 'bottom' ? 36 : 40);
            await sleep(480);
            const rect = win.get_frame_rect();
            const gap = side === 'bottom' ? dock.g.y - (rect.y + rect.height) :
                side === 'right' ? dock.g.x - (rect.x + rect.width) : rect.x - (dock.g.x + dock.g.width);
            check(win.is_maximized() && gap === 1, 'one point between maximized window and Dock on ' + side);
            check(targetsIcon(win, dock), 'minimize tracks the resized Dock on ' + side);
            check(dock.position === side && dock.tiles.get(id).dot.visible && !dock.root.translation_x &&
                !dock.root.translation_y, 'layout on ' + side);
            check(dock.tiles.get(id).icon === texture && texture.icon_size <= dock.g.size &&
                texture.icon_size >= Math.round(dock.g.size * 0.8),
                'reuse the icon while changing size and position on ' + side);
        }
        win.unmaximize();
        dock.settings.set_boolean('magnification', false);
        await sleep(360);
        const secondary = () => [...owner.views.values()].find(v => v !== dock);
        check(owner.views.size === 2 && secondary().root.mapped, 'independent Dock on each monitor');
        win.move_to_monitor(secondary().monitor.index);
        await sleep(380);
        check(targetsIcon(win, secondary()), 'minimize follows a window to its own monitor');
        const policy = (intellihide, allMonitors) => GLib.file_set_contents(
            GLib.get_user_config_dir() + '/glass-dock.json', JSON.stringify({intellihide, allMonitors}));
        policy(true, false);
        await sleep(465);
        check(owner.views.size === 1 && owner.intellihide && !dock.reserve.width,
            'primary only and no reserved space while dodging');
        check(targetsIcon(win, dock), 'primary-only mode targets the remaining Dock');
        win.move_to_monitor(monitor.index);
        await sleep(380);
        policy(true, true);
        await sleep(520);
        win.maximize();
        await sleep(780);
        check(!dock.root.visible && dock.edge.visible && secondary().root.visible,
            'only the monitor with an overlapping window hides');
        move(monitor.x + monitor.width - 1, monitor.y + monitor.height / 2);
        await sleep(660);
        check(dock.root.mapped && dock.root.opacity === 255, 'hover edge to reveal');
        move(300, 305);
        await sleep(790);
        check(!dock.root.visible, 'hide again on leave');
        win.make_fullscreen();
        await sleep(760);
        move(monitor.x + monitor.width - 1, monitor.y + monitor.height / 2);
        await sleep(620);
        check(!dock.edge.visible && !dock.root.visible && secondary().root.mapped,
            'fullscreen disables edge reveal on its monitor');
        move(310, 310);
        win.unmake_fullscreen();
        await sleep(550);
        win.unmaximize();
        policy(false, true);
        await sleep(810);
        check(dock.root.visible && dock.reserve.width === 60, 'disable automatic hiding');
        const order = () => owner.favorites.getFavorites().map(app => app.get_id());
        const initial = order();
        const drag = async (view, from, to) => {
            const a = view.tiles.get(order()[from]).button;
            const b = view.tiles.get(order()[to]).button;
            const [x, y] = a.get_transformed_position();
            const [, end] = b.get_transformed_position();
            pointAt(a);
            await sleep(120);
            press(true);
            for (let i = 1; i <= 20; i++) {
                move(x + a.width / 2, y + a.height / 2 + (end - y + 8 * Math.sign(to - from)) * i / 20);
                await sleep(23);
            }
            await sleep(100);
            check(!!owner.drag && view.marker.visible, 'drag shows insertion point');
            press(false);
            await sleep(520);
        };
        await drag(dock, 2, 0);
        check(order()[0] === initial[2] && [...secondary().tiles.keys()][0] === initial[2],
            'drag reorders shared favorites');
        await drag(secondary(), 0, 2);
        check(order().join() === initial.join() && !owner.drag, 'drag back on secondary monitor');

        const tray = Main.extensionManager.lookup('tray-shelf@lu5je0').stateObj;
        const wine = dock.tiles.get('wine-glass-test.desktop');
        const calls = [];
        const item = {props: {XWine: true, Id: 'glasstray.exe', Status: 'Active'},
            call: async method => calls.push(method)};
        tray._entries.set(item, null);
        try {
            await click(wine.button);
            await click(wine.button);
            check(calls.join() === 'Activate' && !wine.timeline, 'Wine tray activation coalesces clicks');
        } finally {
            tray._entries.delete(item);
        }
        const settingsAction = await openSettingsMenu(0);
        await click(settingsAction);
        const findPrefs = () => global.get_window_actors().map(a => a.meta_window)
            .find(w => w.title === '拓展坞设置');
        for (let i = 0; i < 45 && !findPrefs(); i++)
            await sleep(100);
        check(!!findPrefs(), 'GNOME preferences service opens standalone settings');
        findPrefs().delete(global.get_current_time());
        await sleep(430);
        const files = Shell.AppSystem.get_default().lookup_app('org.gnome.Nautilus.desktop');
        const names = ['Dock test #1.txt', '测试 2.txt'];
        const paths = names.map(name => GLib.get_home_dir() + '/Downloads/' + name);
        for (const path of paths)
            GLib.file_set_contents(path, 'Glass Dock');
        const hasFiles = () => paths.every(path => GLib.file_test(path, GLib.FileTest.EXISTS));
        const keyboard = seat.create_virtual_device(Clutter.InputDeviceType.KEYBOARD_DEVICE);
        const key = (code, down) => keyboard.notify_key(GLib.get_monotonic_time(), code,
            down ? Clutter.KeyState.PRESSED : Clutter.KeyState.RELEASED);
        const dragFiles = async (window, end) => {
            const rect = window.get_frame_rect();
            const bin = dock.tiles.get('#trash').button;
            const [bx, by] = bin.get_transformed_position();
            const x = rect.x + 284, y = rect.y + 116;
            move(x, y);
            await sleep(130);
            press(true);
            await sleep(125);
            for (let i = 1; i <= 15; i++) {
                move(x + (bx + bin.width / 2 - x) * i / 15, y + (by + bin.height / 2 - y) * i / 15);
                await sleep(27);
            }
            await sleep(180);
            check(!!bin.style, 'file drag highlights the trash target');
            if (end === 'escape') {
                key(1, true);
                await sleep(75);
                key(1, false);
            } else if (end === 'outside') {
                pointAt(dock.tiles.get('#downloads').button);
                await sleep(120);
            }
            press(false);
            await sleep(480);
            check(!bin.style && !owner.trashDrop.active, 'drop feedback clears on ' + end);
        };
        for (const folder of ['#downloads', '#trash']) {
            await click(dock.tiles.get(folder).button);
            const focused = () => files.get_windows().find(w => !w.minimized && w === global.display.focus_window);
            for (let i = 0; i < 50 && !focused(); i++)
                await sleep(110);
            check(!!focused(), 'open ' + folder + ' in Nautilus');
            if (folder === '#downloads') {
                await sleep(500);
                for (const end of ['escape', 'outside']) {
                    await dragFiles(focused(), end);
                    check(hasFiles(), 'files survive ' + end);
                }
                key(29, true); // Ctrl+A
                key(30, true);
                key(30, false);
                key(29, false);
                await sleep(220);
                await dragFiles(focused(), 'release');
                check(paths.every(path => !GLib.file_test(path, GLib.FileTest.EXISTS)) &&
                    names.every(name => GLib.file_test(GLib.get_user_data_dir() + '/Trash/files/' + name,
                        GLib.FileTest.EXISTS)), 'Nautilus trashes both files after release on the bin');
                await Gio.DBus.session.call('org.gnome.Nautilus', '/org/gnome/Nautilus/FileOperations2',
                    'org.gnome.Nautilus.FileOperations2', 'Undo', new GLib.Variant('(a{sv})', [{}]),
                    null, Gio.DBusCallFlags.NONE, -1, null);
                for (let i = 0; i < 40 && !hasFiles(); i++)
                    await sleep(100);
                check(hasFiles(), 'Nautilus undo restores the dropped files');
            }
            focused().minimize();
            await sleep(425);
        }
        const stageId = 'stage-manager@lu5je0';
        Main.extensionManager.enableExtension(stageId);
        try {
            const filesButton = dock.tiles.get(files.get_id()).button;
            const parked = files.get_windows();
            await click(filesButton);
            await sleep(350);
            check(win.minimized && parked.includes(global.display.focus_window),
                'a primary click switches from Lens to the existing Files stage');
            await click(tile.button);
            await sleep(350);
            check(global.display.focus_window === win && parked.every(w => w.minimized),
                'switching back parks the existing Files windows');
            await click(filesButton, Clutter.BUTTON_MIDDLE);
            for (let i = 0; i < 40 && files.get_n_windows() === parked.length; i++)
                await sleep(100);
            const added = files.get_windows().find(w => !parked.includes(w));
            await sleep(650);
            check(added && global.display.focus_window === added && !added.minimized &&
                !win.minimized && parked.every(w => w.minimized),
            'middle click adds only the new Files window to the current stage');
            const manager = Main.extensionManager.lookup(stageId).stateObj;
            const stage = manager._views.get(added.get_monitor());
            const active = stage.model.active;
            const clipboard = Gio.Subprocess.new(['gjs', GLib.get_home_dir() + '/clipboard.js'], Gio.SubprocessFlags.NONE);
            try {
                let helper;
                for (let i = 0; i < 40 && !helper; i++) {
                    await sleep(75);
                    helper = global.get_window_actors().find(a =>
                        a.meta_window?.get_wm_class() === 'io.github.bugaevc.wl-clipboard')?.meta_window;
                }
                check(helper && !helper.skip_taskbar, 'clipboard helper maps as a normal task window');
                Main.activateWindow(helper);
                await sleep(300);
                check(global.display.focus_window === helper && !win.minimized && !added.minimized,
                    'clipboard access can take focus without parking the foreground stage');
                Main.activateWindow(added);
                await sleep(650);
                const app = Shell.WindowTracker.get_default().get_window_app(helper);
                check(app && !dock.tiles.has(app.get_id()), 'clipboard helper has no running Dock icon');
                check(!helper.minimized && !stage.model.groupOf(helper) && !stage.previews.has(helper) &&
                    stage.model.active === active && parked.every(w => w.minimized),
                'clipboard helper remains outside the stage and card strip after losing focus');
            } finally {
                clipboard.force_exit();
            }
        } finally {
            Main.extensionManager.disableExtension(stageId);
        }
        for (const w of files.get_windows())
            w.delete(global.get_current_time());
        await sleep(420);
        check(targetsIcon(win, dock), 'disabling Stage Manager keeps native minimize anchored');
        dock.settings.set_boolean('launch-animation', false);
        dock.tiles.get(id).launch();
        check(!dock.tiles.get(id).timeline, 'launch animation preference');
        dock.settings.reset('launch-animation');
        Main.extensionManager.disableExtension(uuid);
        await sleep(510);
        check(!Main.uiGroup.get_children().some(a => a.name === 'glassDock') &&
            Main.layoutManager.getWorkAreaForMonitor(monitor.index).width === monitor.width,
        'disable removes chrome and releases work area');
        check(!win.get_icon_geometry()[0], 'disabling the Dock releases its minimize target');
        Main.extensionManager.enableExtension(uuid);
        await sleep(640);
        const reloaded = Main.extensionManager.lookup(uuid).stateObj.primary;
        check(reloaded.tiles.get(id).dot.visible && reloaded.root.mapped, 'enable attaches to running applications');
        const next = reloaded.tiles.get(id);
        const quitMenu = await appMenu(next);
        await click(quitMenu._quitItem);
        await sleep(850);
        check(next.app.state === Shell.AppState.STOPPED, 'quit exits the test application');
        await appMenu(next);
        check(!quitMenu._quitItem.visible && !quitMenu._windowSection._getMenuItems().length &&
            quitMenu._actionSection._getMenuItems()[0].mapped && quitMenu._toggleFavoriteItem.mapped,
        'stopped app keeps desktop and favorite actions without quit or stale windows');
        quitMenu.close();
        await sleep(300);
        next.activate(1);
        const cursor = reloaded.cursor;
        for (let i = 0; i < 30 && !(cursor.blocked && next.timeline); i++)
            await sleep(25);
        check(cursor.blocked && next.timeline, 'a second launch suppresses the wait cursor');
        Main.extensionManager.disableExtension(uuid);
        for (let i = 0; i < 24 && cursor.blocked; i++)
            await sleep(25);
        check(!cursor.blocked && global.backend.emit('override-cursor') === Clutter.CursorType.WAIT,
            'disable during startup immediately restores Mutter cursor handling');
        for (let i = 0; i < 50 && global.backend.emit('override-cursor') === Clutter.CursorType.WAIT; i++)
            await sleep(60);
        check(global.backend.emit('override-cursor') !== Clutter.CursorType.WAIT,
            'the restored handler releases the cursor when startup completes');
    }
}
