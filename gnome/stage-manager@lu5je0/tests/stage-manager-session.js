import Clutter from 'gi://Clutter';
import GLib from 'gi://GLib';
import Meta from 'gi://Meta';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';

const sleep = ms => new Promise(resolve => GLib.timeout_add(GLib.PRIORITY_DEFAULT, ms, () => {
    resolve();
    return GLib.SOURCE_REMOVE;
}));

function check(condition, description) {
    if (!condition)
        throw new Error(description);
    console.log('Stage test passed', description);
}

export default class StageTest extends Extension {
    enable() {
        const dir = GLib.getenv('STAGE_TEST_ROOT');
        if (!dir || dir !== GLib.get_home_dir())
            throw new Error('Run with stage-manager-session.sh');
        this._run(dir).then(() => GLib.file_set_contents(dir + '/result', 'PASS'),
            error => {
                logError(error);
                GLib.file_set_contents(dir + '/result', 'FAIL');
            });
    }

    disable() {}

    async _run(dir) {
        await sleep(1800);
        Main.overview.hide();
        await sleep(450);
        const ext = Main.extensionManager.lookup('stage-manager@lu5je0').stateObj;
        check(ext._settings.get_boolean('active') && ext._signals?.length,
            'stage manager starts active on a fresh login');
        ext._settings.set_boolean('active', false);
        GLib.file_set_contents(dir + '/ready', '');
        let calc, notes;
        for (let i = 0; i < 80 && !(calc && notes); i++) {
            await sleep(100);
            const windows = global.display.get_tab_list(Meta.TabList.NORMAL_ALL, null);
            calc = windows.find(w => w.get_wm_class() === 'org.gnome.Calculator');
            notes = windows.find(w => w.get_wm_class() === 'org.gnome.TextEditor');
        }
        check(calc && notes, 'both windows mapped');
        const seat = global.stage.get_context().get_backend().get_default_seat();
        const pointer = seat.create_virtual_device(Clutter.InputDeviceType.POINTER_DEVICE);
        const screen = seat.create_virtual_device(Clutter.InputDeviceType.TOUCHSCREEN_DEVICE);
        const down = (slot = 0) => screen.notify_touch_down(GLib.get_monotonic_time(), slot, 50, 410);
        const slide = (x, y) => screen.notify_touch_motion(GLib.get_monotonic_time(), 0, x, y);
        const up = (slot = 0) => screen.notify_touch_up(GLib.get_monotonic_time(), slot);
        const move = async (x, y, wait = 90) => {
            pointer.notify_absolute_motion(GLib.get_monotonic_time(), x, y);
            await sleep(wait);
        };
        const press = down => pointer.notify_button(GLib.get_monotonic_time(), 1,
            down ? Clutter.ButtonState.PRESSED : Clutter.ButtonState.RELEASED);
        const click = async (x, y, drop = null) => {
            await move(x, y);
            press(true);
            await sleep(90);
            if (drop)
                await move(...drop);
            press(false);
            await sleep(550);
        };
        await sleep(450);
        notes.activate(global.get_current_time());
        await move(700, 400);
        ext._settings.set_boolean('active', true);
        await sleep(150);
        const view = ext._views.get(0);
        const preview = view.previews.get(calc);
        const mode = Clutter.AnimationMode;
        check(preview.timeline?.get_progress_mode() === mode.EASE_OUT_QUART &&
            preview.frame.tilt > preview.target.tilt, 'parking turns and eases out');
        check(view.buttons[0].get_first_child().get_transition('opacity')?.get_progress_mode() === mode.EASE_OUT_CUBIC,
            'badge fades in with easing');
        await sleep(450);
        check(calc.minimized && !notes.minimized, 'park background window');
        const original = preview.frame;
        check(preview.shade.opacity === 255, 'idle card is shaded');
        await move(50, 410);
        check(preview.timeline?.get_progress_mode() === mode.EASE_OUT_QUART,
            'hover decelerates into the target size');
        await sleep(200);
        check(preview.shade.opacity === 0, 'hover brightens card');
        check(preview.frame.width > original.width && preview.frame.width < original.width * 1.06,
            'hover slightly enlarges card');
        await sleep(800);
        check(preview.shade.opacity === 0 && calc.minimized, 'brightness holds without activation');
        press(true);
        await sleep(70);
        await move(450, 350);
        await move(50, 410);
        press(false);
        await sleep(400);
        check(!ext._drag && calc.minimized && view.model.active[0] === notes,
            'dragging back to the start does not switch windows');
        await move(700, 400);
        await sleep(200);
        check(preview.shade.opacity === 255 && preview.frame.width === original.width,
            'leaving restores shading and size');
        const startMove = async () => {
            const rect = notes.get_frame_rect();
            const x = rect.x + Math.floor(rect.width * 0.44);
            const y = rect.y + 24;
            await move(x, y);
            press(true);
            await sleep(80);
            await move(x - 28, y + 12);
            return {rect, x, y};
        };
        const {rect: old} = await startMove();
        await move(120, 235, 180);
        await move(0, 260, 450);
        check(!ext._moving && notes.get_compositor_private().opacity === 255 &&
            Main.wm._tilePreview?.visible, 'single window keeps native left snap preview despite recent cards');
        press(false);
        await sleep(580);
        check(!notes.minimized && notes.maximized_vertically && notes.get_frame_rect().width === 640 &&
            view.model.active[0] === notes, 'single window snaps left without leaving its stage');
        notes.unmaximize();
        await sleep(450);
        notes.move_frame(true, old.x, old.y);
        await move(700, 400);
        const width = view.layout.width;
        notes.move_frame(true, Math.round(width / 2), old.y);
        await sleep(420);
        check(view.layer.translation_x === 0 && preview.frame.tilt > 0 && !view.edge.visible,
            'a half-covered card stays on the desktop');
        await click(Math.round(width * 0.8), 410);
        check(calc.minimized && global.display.focus_window === notes && !preview.hovered,
            'clicks on the covered part of the card reach the window');
        await move(40, 410);
        check(preview.hovered, 'uncovered part of the card remains interactive');
        await move(700, 400);
        notes.move_frame(true, Math.ceil(width / 5) + 1, old.y);
        await sleep(300);
        check(view.layer.translation_x === 0 && !view.edge.visible, 'more than a fifth remains visible');
        notes.move_frame(true, Math.floor(width / 5), old.y);
        await sleep(90);
        check(view.layer.get_transition('translation-x')?.get_progress_mode() === mode.EASE_IN_OUT_CUBIC &&
            view.layer.translation_x < 0 && view.layer.translation_x > -width && preview.frame.tilt > 0,
            'last fifth slides out with easing before switching to a flat layout');
        await sleep(340);
        check(view.layer.translation_x <= -view.layout.width, 'a fifth remaining hides strip');
        await move(2, 410);
        await sleep(300);
        check(view.layer.translation_x <= -view.layout.width, 'near edge stays hidden');
        await move(0, 110);
        check(view.layer.get_transition('translation-x')?.get_progress_mode() === mode.EASE_OUT_QUART,
            'edge reveal uses non-linear motion');
        check(view.layer.translation_x < 0 && view.layer.translation_x > view.shift - view.layout.width,
            'left edge outside card starts slide');
        await sleep(350);
        check(view.layer.translation_x === 0 && preview.frame.tilt === 0, 'strip slides in flat');
        await move(50, 410);
        await sleep(250);
        check(preview.shade.opacity === 0 && view.layer.translation_x === 0, 'move onto revealed card');
        await move(440, 410);
        check(view.layer.get_transition('translation-x')?.get_progress_mode() === mode.EASE_IN_OUT_CUBIC,
            'strip accelerates and decelerates when hiding');
        await sleep(300);
        check(view.layer.translation_x <= -view.layout.width, 'leaving slides strip out');
        notes.move_frame(true, old.x, old.y);
        await sleep(450);
        check(view.layer.translation_x === 0 && preview.frame.tilt > 0, 'space restored brings back perspective');
        notes.maximize();
        await sleep(650);
        check(view.layer.translation_x <= -view.layout.width, 'maximized window hides strip');
        await move(0, 410);
        await sleep(350);
        check(view.layer.translation_x === 0 && preview.frame.tilt === 0,
            'left edge reveals flat cards over maximized window');
        await move(700, 400);
        notes.unmaximize();
        await sleep(500);
        notes.make_fullscreen();
        await sleep(650);
        check(notes.is_fullscreen() && view.layer.translation_x <= -view.layout.width,
            'fullscreen keeps cards off screen');
        await move(0, 410);
        await sleep(350);
        check(view.layer.translation_x === 0 && preview.frame.tilt === 0 && preview.shade.opacity === 0,
            'reveal flat cards in fullscreen');
        await move(50, 410);
        await sleep(250);
        check(preview.hovered && preview.frame.tilt === 0, 'fullscreen hover stays flat');
        down();
        await sleep(100);
        slide(60, 414);
        await sleep(70);
        check(calc.minimized && ext._drag && !ext._drag.moved, 'slight finger motion is still a tap');
        up();
        await sleep(620);
        check(!calc.minimized && notes.minimized && global.display.focus_window === calc && !ext._drag,
            'lift finger on flat card to switch out of fullscreen');
        await click(50, 410);
        check(notes.is_fullscreen() && !notes.minimized && calc.minimized, 'return to fullscreen');
        notes.unmake_fullscreen();
        await sleep(650);
        await move(800, 350);
        down();
        await sleep(90);
        down(1);
        await sleep(70);
        up(1);
        await sleep(80);
        check(ext._drag && calc.minimized, 'another finger cannot end the active contact');
        slide(360, 320);
        await sleep(260);
        check(ext._drag?.moved && view.previews.get(calc).frame.x > 300,
            'preview follows the finger outside its slot');
        slide(50, 410);
        await sleep(90);
        up();
        await sleep(420);
        check(calc.minimized && !ext._drag && !notes.minimized, 'dragging back cancels touch');
        down();
        await sleep(80);
        up();
        await sleep(620);
        check(!calc.minimized && notes.minimized && !ext._drag, 'tap a perspective card');
        down();
        await sleep(80);
        slide(540, 400);
        await sleep(100);
        up();
        await sleep(620);
        check(!calc.minimized && !notes.minimized && !ext._drag && view.model.active.length === 2,
            'touch drag to join');
        await click(1210, 715);
        check(calc.minimized && notes.minimized, 'show desktop');
        await click(1210, 715);
        check(!calc.minimized && !notes.minimized, 'restore group');
        notes.activate(global.get_current_time());
        await sleep(400);
        const buffer = notes.get_buffer_rect();
        const {rect: before, x: grabX, y: grabY} = await startMove();
        const checkAnchor = label => {
            const [x, y] = global.get_pointer();
            const clone = ext._moving.preview.incoming;
            const [ok, u, v] = clone.transform_stage_point(x, y);
            check(ok && Math.hypot(u - (grabX - buffer.x), v - (grabY - buffer.y)) < 1,
                `pointer stays on the grabbed title-bar pixel ${label}`);
        };
        await move(260, 235, 180);
        check(ext._moving && !ext._moving.preview && notes.get_compositor_private().opacity === 255,
            'a multi-window stage stays full size away from the strip');
        await move(145, 235, 180);
        const midway = ext._moving?.preview?.frame.width;
        check(midway > view.layout.width && midway < before.width, 'title drag shrinks before release');
        checkAnchor('midway');
        await move(grabX, grabY, 200);
        check(!ext._moving?.preview && notes.get_compositor_private().opacity === 255,
            'pulling back restores the real window while still dragging');
        await move(180, 240, 180);
        await move(0, 260, 450);
        check(ext._moving?.preview?.frame.width < midway && !Main.wm._tilePreview?.visible &&
            !notes.minimized, 'left edge reserves a card without showing half-screen tiling');
        checkAnchor('at the edge');
        press(false);
        await sleep(660);
        check(notes.minimized && !calc.minimized && view.model.active[0] === calc &&
            !notes.maximized_vertically && !ext._moving &&
            view.model.recent[0].includes(notes), 'release at screen edge parks the dragged window');
        await click(50, Math.round(view.layout.y + view.layout.height / 2));
        const restored = notes.get_frame_rect();
        check(!notes.minimized && !notes.maximized_vertically && !notes.maximized_horizontally &&
            restored.width === before.width && restored.height === before.height &&
            restored.x === before.x && restored.y === before.y, 'restore original position and size after left drop');
        ext._settings.set_boolean('active', false);
        calc.minimize();
        await sleep(350);
        ext._settings.set_boolean('active', true);
        await sleep(500);
        ext._settings.set_boolean('active', false);
        check(calc.minimized && !notes.minimized, 'preserve user minimization');

        // Use three slots to catch unintended movement of neighbouring cards.
        calc.unminimize();
        GLib.file_set_contents(dir + '/more', '');
        let windows;
        for (let i = 0; i < 60; i++) {
            await sleep(100);
            windows = global.display.get_tab_list(Meta.TabList.NORMAL_ALL, null);
            if (windows.length === 4)
                break;
        }
        check(windows.length === 4, 'four clients ready for rapid switches');
        await sleep(450);
        ext._settings.set_boolean('active', true);
        await sleep(550);
        const stacks = ext._views.get(0);
        const editors = stacks.model.groupOf(notes);
        check(editors.length === 3, 'group editor windows by app');
        if (stacks.model.active !== editors)
            await click(50, 410);
        await click(50, 410);
        check(stacks.model.active[0] === calc, 'switch from editors to calculator');
        const clickBadge = async () => {
            const badge = stacks.buttons[0].get_first_child();
            const [x, y] = badge.get_transformed_position();
            await click(Math.round(x + badge.width / 2), Math.round(y + badge.height / 2));
        };
        await clickBadge();
        check(stacks.expanded === editors && stacks.buttons.length === 3 &&
            editors.every(w => w.minimized), 'badge spreads live previews without activating the stack');
        await click(1210, 715);
        check(!stacks.expanded && stacks.buttons.length === 1 && !calc.minimized,
            'wallpaper collapses previews before clearing the stage');
        await clickBadge();
        const chosen = editors[1];
        await click(60, 410, [760, 410]);
        check(stacks.model.active.length === 2 && stacks.model.active.includes(chosen) &&
            editors.length === 2 && editors.every(w => w.minimized) && !calc.minimized,
            'drag only the selected window off the expanded stack');
        const pos = chosen.get_frame_rect();
        const titleX = pos.x + Math.floor(pos.width * 0.44);
        await move(titleX, pos.y + 24);
        press(true);
        await sleep(90);
        await move(titleX - 30, pos.y + 26);
        await move(110, 300, 160);
        await move(0, 300, 410);
        press(false);
        await sleep(650);
        check(editors[0] === chosen && editors.length === 3 && stacks.buttons.length === 1 &&
            stacks.model.active[0] === calc, 'return to the existing application stack');
        await click(60, 410, [760, 410]);
        check(stacks.model.active[0] === chosen && editors.length === 2 && editors.every(w => w.minimized),
            'drag only the top window from a collapsed stack');
        await click(60, 410);
        check(stacks.model.active === editors && editors.every(w => !w.minimized) &&
            calc.minimized && chosen.minimized, 'ordinary click switches the entire group');
        ext._settings.set_boolean('group-apps', false);
        await sleep(550);
        const multi = ext._views.get(0);
        check(multi.buttons.length === 3, 'separate editor windows');
        for (let i = 0; i < 15; i++) {
            const index = i % 3;
            const slots = multi.model.recent;
            const previous = multi.model.active;
            const expected = multi.model.recent[index][0];
            const y = multi.layout.y + (index + 0.5) * multi.layout.height;
            await move(50, Math.round(y), 40);
            press(true);
            await sleep(35);
            press(false);
            await sleep(55);
            slots[index] = previous;
            check(multi.model.active[0] === expected && !expected.minimized &&
                multi.model.recent.every((group, slot) => group === slots[slot]),
                `rapid switch ${i + 1} hits slot ${index + 1}`);
        }
        const incoming = multi.previews.get(multi.model.active[0]);
        check(incoming.incoming.get_parent() === multi.container &&
            incoming.source.opacity === 0, 'incoming window flies in front of the strip');
        ext._settings.set_boolean('active', false);
        await sleep(450);
        check(!ext._views.size && !ext._watched.size &&
            windows.every(w => !w.minimized && !w.get_compositor_private().transform_set &&
                w.get_compositor_private().opacity === 255),
            'disable during animation restores all four windows and their opacity');
        notes.activate(global.get_current_time());
        await sleep(200);
        ext._settings.set_boolean('active', true);
        await sleep(600);
        const reopened = ext._views.get(0);
        const index = reopened.model.recent.findIndex(group => group.includes(calc));
        await move(50, Math.round(reopened.layout.y + (index + 0.5) * reopened.layout.height));
        press(true);
        await sleep(60);
        press(false);
        await sleep(100);
        check(reopened.previews.get(calc)?.incoming, 'calculator is expanding before close');
        calc.delete(global.get_current_time());
        await sleep(800);
        check(!ext._owned.has(calc) && !ext._watched.has(calc) && !reopened.previews.has(calc) &&
            reopened.container.get_n_children() === 0 && reopened.base.get_n_children() === 1, 'close during animation removes both overlays');
        ext._settings.set_boolean('active', false);
    }
}
