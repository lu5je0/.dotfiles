import GdkPixbuf from 'gi://GdkPixbuf';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Meta from 'gi://Meta';
import Shell from 'gi://Shell';
import St from 'gi://St';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';

const sleep = ms => new Promise(resolve => GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
    resolve();
    return GLib.SOURCE_REMOVE;
}));

function check(ok, message) {
    if (!ok)
        throw new Error(message);
    console.log('Decoration test passed', message);
}

async function sample(win, name) {
    const stream = Gio.MemoryOutputStream.new_resizable();
    await new Shell.Screenshot().screenshot(false, stream);
    stream.close(null);
    const bytes = stream.steal_as_bytes();
    const out = GLib.getenv('DECORATION_TEST_OUTPUT');
    if (out)
        GLib.file_set_contents(out + '/' + name + '.png', bytes.toArray());
    const image = GdkPixbuf.Pixbuf.new_from_stream(Gio.MemoryInputStream.new_from_bytes(bytes), null);
    const pixels = image.get_pixels();
    const scale = image.width / global.stage.width;
    const rect = win.get_frame_rect();
    const red = (x, y) => pixels[Math.floor(y * scale) * image.rowstride +
        Math.floor(x * scale) * image.n_channels];
    const x = rect.x + rect.width / 4;
    if (!win.is_maximized()) {
        return Array.from({length: 18}, (_, i) => [
            red(x, rect.y - i - 1), red(rect.x + rect.width + i, rect.y + 80),
            red(x, rect.y + rect.height + i),
        ]).flat();
    }
    const top = [2, 5, 12].map(distance => red(x, rect.y - distance));
    const side = [2, 15].map(distance => red(rect.x + rect.width + distance, rect.y + 40));
    check(top[0] < top[1] && top[1] < top[2] && top[2] >= 254 && top[0] >= 237,
        name + ' soft top edge ' + top);
    check(side[0] < side[1] && side[1] >= 254, name + ' shadow in reserved Dock space ' + side);
}

export default class Test extends Extension {
    enable() {
        const dir = GLib.getenv('DECORATION_TEST_ROOT');
        if (!dir || dir !== GLib.get_home_dir())
            throw new Error('Run from tests/session.sh');
        this._run(dir).then(() => GLib.file_set_contents(dir + '/result', 'PASS'), error => {
            logError(error);
            GLib.file_set_contents(dir + '/result', 'FAIL');
        });
    }

    disable() {}

    async _run(dir) {
        await sleep(1600);
        Main.overview.hide();
        await sleep(400);
        const ext = Main.extensionManager.lookup('window-decorations@lu5je0').stateObj;
        Main.panel.set_style('background-color: transparent; box-shadow: none;');
        const background = new St.Widget({width: global.stage.width, height: global.stage.height,
            style: 'background-color: white;'});
        Main.layoutManager._backgroundGroup.add_child(background);
        const reserve = new St.Widget({x: global.stage.width - 60, width: 60, height: global.stage.height});
        Main.layoutManager.addChrome(reserve, {affectsStruts: true});
        GLib.file_set_contents(dir + '/ready', '');
        let win;
        for (let i = 0; i < 75 && !win; i++) {
            await sleep(100);
            win = global.display.get_tab_list(Meta.TabList.NORMAL_ALL, null)[0];
        }
        check(win, 'client mapped');
        const actor = win.get_compositor_private();
        const effect = () => actor.get_effect('window-decorations');
        await sleep(620);
        check(effect()?.target && !effect().failed && effect().style.strength > 0, 'normal window with shadow');
        check(effect().style.radius === 23, 'dotfiles take priority over bundled rules at startup');
        win.maximize();
        await sleep(660);
        check(win.is_maximized() && effect()?.style.radius > 0 && effect().style.strength > 0 &&
            effect().target.width === win.get_frame_rect().width, 'maximized with corners and shadow');
        await sample(win, 'editor');
        const path = dir + '/.dotfiles/gnome/window-decorations@lu5je0/config.json';
        GLib.file_set_contents(path, '{"rules":[{"match":["chatgpt","codex"],"radius":12}]}');
        await sleep(520);
        check(effect()?.style.radius === 12 && effect().style.strength > 0 && !effect().failed,
            'maximized editor keeps 12px corners and shadow without an allowlist entry');
        win.unmaximize();
        await sleep(650);
        check(!effect(), 'restoring an unlisted window removes the entire effect');
        win.maximize();
        await sleep(650);
        check(effect()?.style.radius === 12 && effect().target.width === win.get_frame_rect().width,
            'maximizing an unlisted window attaches the effect');
        win.make_fullscreen();
        await sleep(650);
        check(win.is_fullscreen() && !effect(), 'fullscreen bypasses the maximized fallback');
        win.unmake_fullscreen();
        await sleep(650);
        check(win.is_maximized() && effect()?.style.radius === 12, 'leaving fullscreen restores unlisted corners');
        GLib.file_set_contents(path, '{"defaults":{"radius":15},"rules":[]}');
        await sleep(520);
        check(effect()?.style.radius === 15, 'maximized fallback tracks defaults with an empty allowlist');
        GLib.unlink(path);
        await sleep(520);
        check(effect()?.style.radius === 12, 'removing dotfiles config restores the bundled rules');
        GLib.file_set_contents(path, '{"rules":[{"match":["*"],"radius":19}]}');
        await sleep(520);
        check(effect()?.style.radius === 19, 'atomic config reload while maximized');
        GLib.file_set_contents(path, '{"rules":[');
        await sleep(510);
        check(effect()?.style.radius === 19, 'bad config preserves the last valid rules');
        win.make_fullscreen();
        await sleep(700);
        check(win.is_fullscreen() && !effect(), 'fullscreen is independent of maximize');
        win.unmake_fullscreen();
        await sleep(650);
        check(effect()?.style.radius === 19, 'leaving fullscreen reattaches the effect');
        win.unmaximize();
        await sleep(650);
        check(effect()?.style.strength > 0 && !effect().failed, 'unmaximize restores shadow');
        ext.disable();
        check(!effect(), 'disable removes the effect');
        ext.enable();
        await sleep(420);
        check(effect()?.target && !effect().failed && effect().style.radius === 12,
            'invalid dotfiles at startup fall back to bundled rules');
        win.delete(global.get_current_time());
        await sleep(700);
        check(!ext._windows.has(actor), 'closing releases window state');
        GLib.file_set_contents(dir + '/terminal', '');
        let kitty;
        for (let i = 0; i < 50 && !kitty; i++) {
            await sleep(100);
            kitty = global.display.get_tab_list(Meta.TabList.NORMAL_ALL, null)
                .find(w => w.get_wm_class() === 'kitty');
        }
        check(kitty, 'Wayland kitty mapped');
        const checkTitle = label => {
            const frame = kitty.get_frame_rect();
            const buffer = kitty.get_buffer_rect();
            const fx = kitty.get_compositor_private().get_effect('window-decorations');
            check(frame.y < buffer.y && !fx.failed && fx.target.height === frame.height &&
                fx.target.top <= frame.y - buffer.y, label);
        };
        await sleep(560);
        checkTitle('kitty title bar above the main surface is in the render target');
        kitty.maximize();
        await sleep(650);
        checkTitle('maximized kitty keeps the title bar with shadow');
        await sample(kitty, 'kitty');
        kitty.delete(global.get_current_time());
        if (GLib.getenv('DECORATION_TEST_CHROME') !== '1')
            return;
        GLib.file_set_contents(path, '{"rules":[]}');
        GLib.file_set_contents(dir + '/chrome', '');
        let chrome;
        for (let i = 0; i < 80 && !chrome; i++) {
            await sleep(100);
            chrome = global.display.get_tab_list(Meta.TabList.NORMAL_ALL, null)
                .find(w => /chrome/i.test(w.get_wm_class()));
        }
        check(chrome, 'Chrome mapped');
        const fx = () => chrome.get_compositor_private().get_effect('window-decorations');
        chrome.unmaximize();
        await sleep(700);
        check(!fx(), 'unlisted Chrome is untouched when restored');
        chrome.move_resize_frame(true, 120, 120, 900, 540);
        await sleep(400);
        const native = await sample(chrome, 'native');
        GLib.file_set_contents(path, '{"rules":[{"match":["*"]}]}');
        await sleep(520);
        const decorated = await sample(chrome, 'decorated');
        check(fx() && !fx().failed && native.every((v, i) => Math.abs(v - decorated[i]) <= 3),
            'focused top, side and bottom shadows match native Chrome');
        GLib.file_set_contents(path, '{"rules":[]}');
        await sleep(450);
        chrome.maximize();
        await sleep(750);
        check(chrome.is_maximized() && fx()?.style.radius === 12 && fx().style.strength > 0 &&
            !fx().failed, 'maximized Chrome has 12px corners and shadow');
        await sample(chrome, 'chrome');
        chrome.make_fullscreen();
        await sleep(680);
        check(chrome.is_fullscreen() && !fx(), 'fullscreen Chrome bypasses decorations');
        chrome.unmake_fullscreen();
        await sleep(680);
        check(chrome.is_maximized() && fx()?.style.strength > 0, 'Chrome shadow returns after fullscreen');
        chrome.delete(global.get_current_time());
    }
}
