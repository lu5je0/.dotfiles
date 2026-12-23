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
        win.maximize();
        await sleep(660);
        check(win.is_maximized() && effect()?.style.radius > 0 && effect().style.strength === 0 &&
            effect().target.width === actor.width, 'maximized with corners and no shadow');
        const path = dir + '/.dotfiles/nix/nixos/pkgs/window-decorations/config.json';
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
        check(effect()?.target && !effect().failed, 'enable decorates existing windows');
        win.delete(global.get_current_time());
        await sleep(700);
        check(!ext._windows.has(actor), 'closing releases window state');
    }
}
