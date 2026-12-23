import GLib from 'gi://GLib';
import Meta from 'gi://Meta';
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
        check(win.is_maximized() && effect()?.style.radius > 0 && effect().style.strength === 0 &&
            effect().target.width === win.get_frame_rect().width, 'maximized with corners and no shadow');
        const path = dir + '/.dotfiles/gnome/window-decorations@lu5je0/config.json';
        GLib.file_set_contents(path, '{"rules":[{"match":["chatgpt","codex"],"radius":12}]}');
        await sleep(520);
        check(effect()?.style.radius === 12 && effect().style.strength === 0 && !effect().failed,
            'maximized editor keeps 12px corners without an allowlist entry');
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
        checkTitle('maximized kitty keeps the title bar without shadow padding');
        kitty.delete(global.get_current_time());
    }
}
