import Clutter from 'gi://Clutter';
import GLib from 'gi://GLib';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';

const sleep = ms => new Promise(resolve => GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
    resolve();
    return GLib.SOURCE_REMOVE;
}));

function check(ok, description) {
    if (!ok)
        throw new Error(description);
    console.log('Tray passed', description);
}

export default class TrayTest extends Extension {
    enable() {
        const home = GLib.getenv('TRAY_TEST_HOME');
        if (!home || home !== GLib.get_home_dir() || this.started)
            return;
        this.started = true;
        this.run().then(() => GLib.file_set_contents(home + '/result', 'PASS'), error => {
            logError(error);
            GLib.file_set_contents(home + '/result', 'FAIL');
        });
    }

    disable() {}

    async run() {
        await sleep(1200);
        // Adding an input device while a popup owns the grab can dismiss it.
        const pointer = global.stage.get_context().get_backend().get_default_seat()
            .create_virtual_device(Clutter.InputDeviceType.POINTER_DEVICE);
        pointer.notify_absolute_motion(GLib.get_monotonic_time(), 400, 300);
        Main.overview.hide();
        await sleep(650);
        const tray = Main.extensionManager.lookup('tray-shelf@lu5je0').stateObj;
        const {_arrow: arrow, _scroll: scroll, _grid: grid} = tray;
        // Multiple instances share one layout entry. Only active, unpinned icons count.
        const item = id => ({props: {Id: id, IconName: 'folder-symbolic'}});
        tray._save([['pinned', false], ['hidden', true]]);
        tray._update(item('pinned'));
        check(!arrow.container.visible, 'no arrow for pinned icons alone');
        const hidden = [];
        const layout = async (count, columns, rows) => {
            while (hidden.length < count) {
                const next = item('hidden');
                hidden.push(next);
                tray._update(next);
            }
            while (hidden.length > count)
                tray._remove(hidden.pop());
            if (!arrow.menu.isOpen) {
                await sleep(100);
                arrow.menu.open();
            }
            await sleep(250);
            const width = columns * 28 + (columns - 1) * 2 + 16;
            const height = rows * 28 + (rows - 1) * 2 + 10;
            check(scroll.mapped && scroll.width === width && scroll.height === height &&
                grid.get_first_child().get_n_children() === columns &&
                grid.get_n_children() === Math.ceil(count / columns) &&
                scroll.vscrollbar_visible === (count > 16),
            `${count} icons in ${scroll.width}×${scroll.height} viewport, scrollbar ${scroll.vscrollbar_visible}`);
        };
        await layout(1, 1, 1);
        await layout(2, 2, 1);
        await layout(3, 2, 2);
        await layout(4, 2, 2);
        await layout(5, 3, 2);
        await layout(9, 3, 3);
        await layout(10, 4, 3);
        await layout(16, 4, 4);
        await layout(17, 4, 4);
        await layout(21, 4, 4);
        const adjustment = scroll.vadjustment;
        const first = grid.get_first_child().get_first_child();
        const [x, top] = first.get_transformed_position();
        pointer.notify_absolute_motion(GLib.get_monotonic_time(), x + first.width / 2, top + first.height / 2);
        await sleep(100);
        for (let i = 0; i < 5; i++) {
            pointer.notify_discrete_scroll(GLib.get_monotonic_time(),
                Clutter.ScrollDirection.DOWN, Clutter.ScrollSource.WHEEL);
            await sleep(100);
        }
        const last = grid.get_last_child().get_last_child();
        const y = last.get_transformed_position()[1] - scroll.get_transformed_position()[1];
        check(arrow.menu.isOpen && adjustment.value > 0 && y >= 0 && y + last.height <= scroll.height,
            'scrolling over an icon reveals the final row without closing the popup');
        await layout(16, 4, 4);
        check(adjustment.value === 0, 'shrinking to four rows removes the scroll offset');
        await layout(1, 1, 1);
        hidden[0].props.Status = 'Passive';
        tray._update(hidden[0]);
        check(!arrow.menu.isOpen && !arrow.container.visible, 'last icon becoming passive closes the menu');
    }
}
