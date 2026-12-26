import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import GdkPixbuf from 'gi://GdkPixbuf';
import Shell from 'gi://Shell';
import St from 'gi://St';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';

const sleep = ms => new Promise(resolve => GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
    resolve();
    return GLib.SOURCE_REMOVE;
}));

function check(ok, description) {
    if (!ok)
        throw new Error(description);
    console.log('Panel passed', description);
}

async function capture(name) {
    const stream = Gio.MemoryOutputStream.new_resizable();
    await new Shell.Screenshot().screenshot(false, stream);
    stream.close(null);
    const bytes = stream.steal_as_bytes();
    const out = GLib.getenv('PANEL_TEST_OUTPUT');
    if (out)
        GLib.file_set_contents(out + '/' + name + '.png', bytes.toArray());
    const image = GdkPixbuf.Pixbuf.new_from_stream(Gio.MemoryInputStream.new_from_bytes(bytes), null);
    const pixels = image.get_pixels();
    return (x, y) => pixels[y * image.rowstride + x * image.n_channels];
}

export default class PanelTest extends Extension {
    enable() {
        const home = GLib.getenv('PANEL_TEST_HOME');
        if (!home || home !== GLib.get_home_dir() || this.started)
            return;
        this.started = true;
        this.run(home).then(() => GLib.file_set_contents(home + '/result', 'PASS'), error => {
            logError(error);
            GLib.file_set_contents(home + '/result', 'FAIL');
        });
    }

    disable() {}

    async run(home) {
        await sleep(1400);
        Main.overview.hide();
        await sleep(850);
        const uuid = 'gradient-panel@lu5je0';
        const extension = () => Main.extensionManager.lookup(uuid).stateObj;
        const panel = Main.panel;
        const h = panel.height;
        check(extension()?.shade?.mapped !== undefined && h > 0, 'extension enabled');
        const bg = new Gio.Settings({schema_id: 'org.gnome.desktop.background'});
        const wallpaper = async (name, path) => {
            const uri = Gio.File.new_for_path(path).get_uri();
            bg.set_string('picture-uri-dark', uri);
            bg.set_string('picture-uri', uri);
            bg.set_string('picture-options', 'zoom');
            await sleep(1400);
            return capture(name);
        };
        const testImage = async (name, color, mixed = false) => {
            const image = GdkPixbuf.Pixbuf.new(GdkPixbuf.Colorspace.RGB, false, 8, 320, 200);
            image.fill(color);
            if (mixed)
                image.new_subpixbuf(160, 0, 160, 200).fill(0x101010ff);
            const path = home + '/' + name + '.png';
            image.savev(path, 'png', [], []);
            return wallpaper(name, path);
        };
        const white = await testImage('white', 0xffffffff);
        const clock = Main.panel.statusArea.dateMenu._clockDisplay;
        const whiteClock = () => clock.get_theme_node().get_foreground_color().red === 255;
        const shaded = () => extension().shade.mapped && whiteClock();
        check(shaded() && Math.abs(white(240, 2) - 176) <= 3, 'white wallpaper keeps the gradient and white clock');
        const checkInk = (left, right, label) => {
            let light = 0;
            let shadow = 0;
            for (let y = 0; y < h; y++) {
                for (let x = left; x < right; x++) {
                    const value = white(x, y);
                    if (value > 235)
                        light++;
                    if (value < white(240, y) - 12)
                        shadow++;
                }
            }
            check(light > 10 && shadow === 0, label + ' shows white pixels without a drop shadow');
        };
        checkInk(panel.width / 2 - 80, panel.width / 2 + 80, 'clock');
        checkInk(panel.width - 85, panel.width, 'status area');
        checkInk(0, 85, 'workspace indicator');
        const animation = Main.wm._workspaceAnimation;
        animation._switchWorkspaceBegin({confirmSwipe() {}}, 0);
        animation._switchWorkspaceUpdate(null, 0.5);
        await sleep(100);
        const halfway = await capture('halfway');
        check([240, panel.width - 240].every(x =>
            [2, 38, 78].every(y => halfway(x, y) === white(x, y))),
        'both sliding wallpapers retain the exact gradient profile');
        animation._switchWorkspaceEnd(null, 150, 0);
        await sleep(350);
        const cancelled = await capture('cancelled');
        check(!animation._switchData && cancelled(240, 2) === white(240, 2),
            'cancelling a swipe restores a single shade');
        Main.overview.show();
        await sleep(750);
        check(whiteClock() && extension().shade.visible, 'overview keeps white text and the shade enabled');
        Main.overview.hide();
        await sleep(780);
        check(shaded(), 'overview exit keeps white text and shade');
        const black = await testImage('black', 0x000000ff);
        check(black(240, 2) === 0 && shaded(), 'black wallpaper stays black with white text and shade');
        const mixed = await testImage('mixed', 0xffffffff, true);
        const end = extension().shade.height;
        check(Math.abs(mixed(240, 1) - 176) <= 3, 'top of gradient at 31 percent');
        check(end === 76 && Math.abs(mixed(240, 38) - 212.5) <= 0.5, 'measured gradient height and midpoint');
        check(mixed(240, end + 2) === 255 && Math.abs(mixed(240, h) - mixed(240, h - 1)) < 5,
            'shade continues past the panel without a seam');
        check(panel.height === h && !extension().shade.reactive, 'keeps panel height and passes input through');
        const surface = new St.Widget({x: 200, y: h, width: 180, height: 100, style: 'background-color: white;'});
        global.window_group.insert_child_above(surface, Main.layoutManager._backgroundGroup);
        await sleep(140);
        const edge = await capture('edge');
        check(edge(240, h + 1) === 255 && edge(410, h + 1) < 230,
            'the shade stays behind foreground content at the work area edge');
        surface.destroy();
        const photo = GLib.getenv('PANEL_TEST_WALLPAPER');
        if (photo)
            await wallpaper('photo', photo);
        bg.set_string('primary-color', '#ffffff');
        bg.set_string('picture-options', 'none');
        await sleep(1100);
        check(shaded(), 'solid white desktop keeps white text and shade');
        bg.set_string('primary-color', '#000000');
        await sleep(850);
        check(shaded(), 'solid black desktop keeps white text and shade');
        bg.set_string('primary-color', '#ffffff');
        await sleep(850);
        Main.extensionManager.disableExtension(uuid);
        await sleep(400);
        check(!panel.has_style_class_name('gradient-panel') &&
            !Main.layoutManager._backgroundGroup.get_children().some(a => a.name === 'gradient-panel-shade'),
        'disable restores the panel and removes shade');
        Main.extensionManager.enableExtension(uuid);
        await sleep(500);
        check(panel.has_style_class_name('gradient-panel') && shaded(), 're-enable restores white text and shade');
        GLib.file_set_contents(home + '/launch', '1');
        for (let i = 0; i < 60 && !global.display.focus_window; i++)
            await sleep(100);
        const window = global.display.focus_window;
        check(window, 'test window ready');
        window.maximize();
        await sleep(750);
        const maximized = await capture('maximized');
        check(window.is_maximized() && shaded() && Math.abs(maximized(240, 2) - 176) <= 3,
            'maximized window keeps the panel gradient and white clock');
    }
}
