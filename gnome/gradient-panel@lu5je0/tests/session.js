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
        check(white(240, 2) === 255 && panel.has_style_class_name('dark-ink'), 'white wallpaper stays white');
        const clock = Main.panel.statusArea.dateMenu._clockDisplay;
        check(clock.get_theme_node().get_foreground_color().red < 40, 'clock uses dark ink');
        Main.overview.show();
        await sleep(750);
        check(!panel.has_style_class_name('dark-ink') && !extension().shade.visible, 'overview keeps light text');
        Main.overview.hide();
        await sleep(780);
        check(panel.has_style_class_name('dark-ink'), 'overview exit restores dark ink');
        const black = await testImage('black', 0x000000ff);
        check(black(240, 2) === 0 && !panel.has_style_class_name('dark-ink'), 'black wallpaper stays black');
        check(clock.get_theme_node().get_foreground_color().red > 230, 'clock uses light ink');
        const mixed = await testImage('mixed', 0xffffffff, true);
        const end = extension().shade.height;
        check(Math.abs(mixed(240, 1) - 176) <= 3, 'top of gradient at 31 percent');
        check(Math.abs(mixed(240, Math.floor(end / 2)) - 216) <= 4, 'smooth midpoint');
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
        check(panel.has_style_class_name('dark-ink'), 'solid desktop color');
        bg.set_string('primary-color', '#000000');
        await sleep(850);
        check(!panel.has_style_class_name('dark-ink') && !extension().shade.visible,
            'switching the desktop color to black updates contrast');
        bg.set_string('primary-color', '#ffffff');
        await sleep(850);
        Main.extensionManager.disableExtension(uuid);
        await sleep(400);
        check(!panel.has_style_class_name('gradient-panel') && !panel.has_style_class_name('dark-ink') &&
            !Main.layoutManager._backgroundGroup.get_children().some(a => a.name === 'gradient-panel-shade'),
        'disable restores the panel and removes shade');
        Main.extensionManager.enableExtension(uuid);
        await sleep(500);
        check(panel.has_style_class_name('gradient-panel') && panel.has_style_class_name('dark-ink'),
            're-enable refreshes contrast');
    }
}
