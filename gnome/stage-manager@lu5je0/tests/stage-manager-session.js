import Clutter from 'gi://Clutter';
import GLib from 'gi://GLib';
import Meta from 'gi://Meta';
import Shell from 'gi://Shell';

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

function findPreview(actor, window) {
    if (actor instanceof Shell.WindowPreview && actor.metaWindow === window && actor.is_mapped())
        return actor;
    for (const child of actor.get_children()) {
        const preview = findPreview(child, window);
        if (preview)
            return preview;
    }
    return null;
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
        const keyboard = seat.create_virtual_device(Clutter.InputDeviceType.KEYBOARD_DEVICE);
        const key = (symbol, held) => keyboard.notify_keyval(GLib.get_monotonic_time(), symbol,
            held ? Clutter.KeyState.PRESSED : Clutter.KeyState.RELEASED);
        const pressCtrlT = async modifier => {
            key(Clutter.KEY_Control_L, true);
            key(modifier, true);
            key(Clutter.KEY_t, true);
            await sleep(50);
            key(Clutter.KEY_t, false);
            key(modifier, false);
            key(Clutter.KEY_Control_L, false);
            await sleep(200);
        };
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
            // Allow the release event and the last paint at 30 Hz.
            await sleep(620);
        };
        await sleep(450);
        notes.activate(global.get_current_time());
        await move(700, 400);
        await pressCtrlT(Clutter.KEY_Alt_L);
        check(!notes.is_above(), 'Ctrl+Alt+T leaves the window unpinned');
        await pressCtrlT(Clutter.KEY_Super_L);
        check(notes.is_above() && !calc.is_above(), 'TileWindow pins only the focused window with Stage Manager off');
        await pressCtrlT(Clutter.KEY_Super_L);
        check(!notes.is_above(), 'Ctrl+Super+T unpins the window with Stage Manager off');
        ext._settings.set_boolean('active', true);
        await sleep(150);
        const view = ext._views.get(0);
        let preview = view.previews.get(calc);
        const mode = Clutter.AnimationMode;
        check(preview.timeline?.get_duration() === 520 && preview.frame.tilt > preview.target.tilt &&
            preview.flight.phase > 0.2 && preview.flight.phase < 0.65,
            'parking accelerates into the turn before settling');
        check(view.buttons[0].get_first_child().get_transition('opacity')?.get_progress_mode() === mode.EASE_OUT_CUBIC,
            'badge fades in with easing');
        const parking = preview.timeline;
        await move(50, 410, 65);
        check(preview.timeline === parking && preview.flight?.target.width > preview.target.width,
            'hover enlarges the destination without interrupting parking');
        await move(700, 400, 150);
        await move(50, 410, 510);
        check(!preview.timeline && !preview.hoverTimeline &&
            Math.abs(preview.frame.width - preview.target.width * 1.08) < 0.01,
            'late hover finishes across landing without a second animation');
        await move(700, 400, 510);
        check(calc.minimized && !notes.minimized, 'park background window');
        const raise = view.layer.set_child_above_sibling;
        let restacks = 0;
        view.layer.set_child_above_sibling = function (...args) {
            restacks++;
            return raise.apply(this, args);
        };
        ext._render(view);
        delete view.layer.set_child_above_sibling;
        check(restacks === 0 && view.layer.get_last_child() === view.buttons[0],
            'unchanged cards keep hit targets on top without restacking');
        const original = preview.frame;
        const corners = preview.shade.get_parent().get_effect('card-corners');
        check(corners?.get_enabled() && !preview.source.get_effect('card-corners'),
            'only the preview gets the card corner mask');
        check(preview.shade.opacity === 255, 'idle card is shaded');
        // Sample the sweep on the animation clock. At 30 Hz the input
        // event alone can take most of a frame to reach the button.
        const sweepTo = async (x, y, hovered, ms) => {
            await move(x, y, 25);
            for (let i = 0; i < 45; i++) {
                if (preview.hovered === hovered && preview.timeline?.feedback?.ms >= ms)
                    return;
                await sleep(5);
            }
            throw new Error('missing hover animation during sweep');
        };
        await sweepTo(50, 410, true, 65);
        await sweepTo(700, 400, false, 40);
        const sweep = (preview.frame.width / original.width - 1) / 0.08;
        check(sweep > 0.14 && sweep < 0.62 && preview.shade.opacity > 80 && preview.shade.opacity < 210,
            'a brief pass continues smoothly without flashing to full brightness');
        await sleep(480);
        const button = view.buttons[0];
        let firstWidth;
        const hoverId = button.connect_after('notify::hover', () => {
            firstWidth = preview.frame.width;
        });
        await move(50, 410);
        button.disconnect(hoverId);
        check(firstWidth > original.width && firstWidth < original.width * 1.08,
            'a settled card starts growing in the pointer entry event');
        const enlarged = original.width * 1.08;
        const growth = () => (preview.frame.width - original.width) / (enlarged - original.width);
        check(preview.timeline?.get_duration() === 440 && growth() < 0.4 &&
            1 - preview.shade.opacity / 255 > growth(),
            'hover starts gently with brightness leading the width');
        await sleep(420);
        check(preview.shade.opacity === 0, 'hover brightens card');
        check(corners.get_enabled(), 'hover retains rounded corners without the shade');
        check(Math.abs(preview.frame.width - enlarged) < 0.01, 'hover enlarges the card by eight percent');
        await move(700, 400, 65);
        check(preview.timeline && growth() < 1 && growth() > 0.5 && preview.shade.opacity > 0,
            'leaving gradually shrinks and dims the card');
        await move(50, 410, 70);
        check(preview.timeline &&
            preview.frame.width <= enlarged, 're-entering reverses the shrink without overshoot');
        await sleep(800);
        check(Math.abs(preview.frame.width - enlarged) < 0.01 &&
            preview.shade.opacity === 0 && calc.minimized, 'size and brightness hold without activation');
        press(true);
        await sleep(150);
        check(preview.frame.width > original.width * 0.94 && preview.frame.width < enlarged,
            'press is still shrinking midway through its measured curve');
        await sleep(360);
        const startWidth = preview.frame.width;
        check(Math.abs(startWidth - original.width * 0.92) < 0.01 && preview.shade.opacity === 0 &&
            calc.minimized, 'holding a mouse press shrinks the bright card without switching');
        await sleep(100);
        check(preview.frame.width === startWidth, 'press holds its size until release or drag');
        const hoverX = original.x - original.width * 0.04;
        const cardRect = calc.get_frame_rect();
        const cardBuffer = calc.get_buffer_rect();
        const checkPull = (x, y) => {
            const [ok, u, v] = preview.clone.transform_stage_point(x, y);
            check(ok && Math.hypot(u + cardBuffer.x - cardRect.x - 48, v + cardBuffer.y - cardRect.y - 24) < 1,
                'pull anchors the pointer near the visible upper-left corner');
        };
        await move(109, 390);
        check(preview.pull?.lift > 0 && preview.pull.lift < 1 &&
            preview.frame.width > startWidth, 'lifting a preview grows it gradually');
        const rising = preview.frame.width;
        await sleep(230);
        check(preview.frame.width > rising && preview.pull.lift === 1,
            'lifting finishes even when the pointer stops');
        const halfway = preview.frame.width;
        check(!preview.pressed && preview.pull.card.width === startWidth,
            'pull starts from the pressed size without a rebound');
        check(halfway > startWidth && halfway < preview.source.width &&
            preview.frame.tilt > 0 && preview.frame.tilt < original.tilt,
            'card grows and straightens before release');
        checkPull(109, 390);
        const shadow = preview.pull.shadow;
        check(shadow?.is_mapped() && shadow.get_next_sibling() === preview.shade.get_parent() &&
            shadow.width === cardRect.width && shadow.height === cardRect.height,
            'drag shadow follows the visible frame outside the clipped surface');
        await move(450, 350);
        check(preview.frame.width === preview.source.width && preview.frame.tilt === 0 &&
            preview.shade.opacity === 0 && calc.minimized, 'pull reaches full size and brightness while held');
        checkPull(450, 350);
        check(!corners.get_enabled(), 'a full-size pull bypasses the extra texture pass');
        const [shadowX, shadowY] = shadow.get_transformed_position();
        check(Math.abs(shadowX - 402) < 1 && Math.abs(shadowY - 326) < 1,
            'drag shadow stays aligned at full size');
        await move(109, 390);
        check(corners.get_enabled(), 'pulling back restores the antialiased card mask');
        check(Math.abs(preview.frame.width - halfway) < 0.01, 'pulling back reverses the same curve');
        await move(50, 410);
        check(Math.abs(preview.frame.width - startWidth) < 0.01 && calc.minimized,
            'a full-size preview shrinks back to card size before release');
        press(false);
        await sleep(100);
        check(preview.timeline?.get_duration() === 520 && preview.frame.width > startWidth &&
            preview.frame.width < enlarged, 'returning to the strip settles without a second turn');
        await sleep(500);
        check(!ext._drag && calc.minimized && view.model.active[0] === notes &&
            preview.clone.get_parent() === view.layer && Math.abs(preview.frame.x - hoverX) < 0.01 &&
            preview.clone.get_n_children() === 1,
            'dragging back to the start does not switch windows');
        press(true);
        await sleep(130);
        await move(94, 406, 180);
        check(ext._drag?.moved && !preview.pull && !preview.pressed && preview.waiting,
            'small movements cancel the click without lifting the window');
        press(false);
        await sleep(530);
        check(!preview.waiting && calc.minimized && view.model.active[0] === notes &&
            Math.abs(preview.frame.width - enlarged) < 0.01, 'short drag returns to hover');
        press(true);
        await sleep(140);
        await move(162, 410, 60);
        check(!!preview.pull, 'moving beyond the card lifts it');
        press(false);
        await sleep(630);
        check(!preview.pull && !ext._drag && calc.minimized && view.model.active[0] === notes,
            'releasing near the strip during lift returns the card');
        await move(700, 400);
        await sleep(420);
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
        await sleep(620);
        check(Math.abs(view.layer.translation_x) < 0.5 && preview.frame.tilt > 0 && !view.edge.visible,
            'a half-covered card stays on the desktop');
        await click(Math.round(width * 0.8), 410);
        check(calc.minimized && global.display.focus_window === notes && !preview.hovered,
            'clicks on the covered part of the card reach the window');
        await move(40, 410);
        check(preview.hovered, 'uncovered part of the card remains interactive');
        await move(700, 400);
        notes.move_frame(true, Math.ceil(width / 5) + 1, old.y);
        await sleep(300);
        check(Math.abs(view.layer.translation_x) < 0.5 && !view.edge.visible, 'more than a fifth remains visible');
        notes.move_frame(true, Math.floor(width / 5), old.y);
        await sleep(90);
        check(view.layer.get_transition('translation-x')?.get_progress_mode() === mode.EASE_IN_OUT_CUBIC &&
            view.layer.translation_x < 0 && view.layer.translation_x > -width && preview.frame.tilt > 0,
            'last fifth slides out with easing before switching to a flat layout');
        await sleep(340);
        check(view.layer.translation_x <= -view.layout.width && !preview.clone.is_mapped(),
            'a fifth remaining unmaps live cards after the slide');
        await move(2, 410);
        await sleep(300);
        check(view.layer.translation_x <= -view.layout.width, 'near edge stays hidden');
        await move(0, 110);
        check(view.collapsed && !view.watch, 'touching the edge briefly does not open the strip');
        await move(40, 110, 280);
        check(view.collapsed && !view.watch, 'moving away cancels the pending reveal');
        await move(0, 110, 330);
        check(view.layer.get_transition('translation-x')?.get_progress_mode() === mode.EASE_OUT_QUART,
            'edge reveal uses non-linear motion');
        check(view.layer.translation_x < 0 && view.layer.translation_x > view.shift - view.layout.width,
            'left edge outside card starts slide');
        await sleep(350);
        check(Math.abs(view.layer.translation_x) < 0.5 && preview.frame.tilt === 0 && preview.clone.is_mapped(),
            'strip slides in flat with live cards mapped again');
        await move(50, 410);
        await sleep(250);
        check(preview.shade.opacity === 0 && Math.abs(view.layer.translation_x) < 0.5, 'move onto revealed card');
        await move(440, 410);
        check(view.layer.get_transition('translation-x')?.get_progress_mode() === mode.EASE_IN_OUT_QUAD,
            'temporary strip accelerates and decelerates when hiding');
        await sleep(300);
        check(view.layer.translation_x <= -view.layout.width, 'leaving slides strip out');
        await move(0, 110, 340);
        check(view.watch && view.layer.translation_x < 0 && view.layer.get_parent() === view.container,
            'temporary strip is still sliding when space becomes available');
        notes.move_frame(true, old.x, old.y);
        await sleep(620);
        check(!view.watch && view.layer.get_parent() === view.base && view.layer.translation_x === 0 &&
            preview.frame.tilt > 0, 'moving the layer back to the desktop finishes the interrupted slide');
        await move(700, 400);
        notes.maximize();
        await sleep(650);
        check(view.layer.translation_x <= -view.layout.width, 'maximized window hides strip');
        await move(0, 410);
        await sleep(940);
        check(!preview.hovered && preview.shade.opacity === 0, 'edge reveal settles at normal size and full brightness');
        check(Math.abs(view.layer.translation_x) < 0.5 && preview.frame.tilt === 0,
            'left edge reveals flat cards over maximized window');
        notes.make_fullscreen();
        await sleep(650);
        check(notes.is_fullscreen() && view.layer.translation_x <= -view.layout.width &&
            !view.edge.visible && !view.watch, 'fullscreen closes an open strip and releases the edge');
        await move(700, 400);
        await move(0, 410);
        await sleep(350);
        check(!view.watch && view.collapsed && !preview.clone.is_mapped(),
            'moving to the left edge in fullscreen leaves the cards hidden');
        await move(700, 400);
        let fullscreenParks = 0;
        const parkId = notes.connect('notify::minimized', () => {
            if (notes.minimized)
                fullscreenParks++;
        });
        Main.activateWindow(calc);
        await sleep(85);
        check(global.display.focus_window === calc && !notes.minimized && view.model.active[0] === notes,
            'brief focus theft leaves the fullscreen stage intact');
        Main.activateWindow(notes);
        await sleep(360);
        check(!view.focusTimer && calc.minimized && !fullscreenParks,
            'focus recovery cancels the pending switch without minimizing fullscreen');
        // Simulate a one-frame surface loss during a display mode change.
        const surface = notes.get_compositor_private();
        surface.hide();
        await move(710, 370, 60);
        press(true);
        await sleep(30);
        press(false);
        surface.show();
        await sleep(270);
        check(!fullscreenParks && !notes.minimized && view.model.active[0] === notes,
            'a click through a missing fullscreen surface cannot show the desktop');
        notes.disconnect(parkId);
        Main.activateWindow(calc);
        await sleep(820);
        check(notes.minimized && !calc.minimized && view.model.active[0] === calc,
            'a sustained switch away from fullscreen still activates the chosen app');
        Main.activateWindow(notes);
        await sleep(660);
        check(notes.is_fullscreen() && !notes.minimized && view.model.active[0] === notes,
            'returning to the fullscreen stage restores the selected app');
        notes.unmake_fullscreen();
        await sleep(650);
        await move(0, 410, 720);
        await move(50, 410);
        await sleep(250);
        preview = view.previews.get(calc);
        check(preview.hovered && preview.frame.tilt === 0, 'leaving fullscreen restores flat hover when maximized');
        check(preview.shade.get_parent().get_effect('card-corners')?.get_enabled(), 'flat cards keep rounded corners');
        down();
        await sleep(100);
        slide(60, 414);
        await sleep(70);
        check(calc.minimized && ext._drag && !ext._drag.moved, 'slight finger motion is still a tap');
        check(preview.pressed && preview.frame.width < preview.target.width * 1.08,
            'a finger press also shrinks a flat card');
        up();
        await sleep(620);
        check(!calc.minimized && notes.minimized && global.display.focus_window === calc && !ext._drag,
            'lift finger on flat card to switch away from a maximized window');
        Main.activateWindow(notes);
        await sleep(260);
        const outgoing = view.previews.get(calc);
        check(view.collapsed && outgoing?.flight && outgoing.clone.is_mapped(),
            'the outgoing window keeps flying after the strip has slid away');
        await sleep(370);
        check(!outgoing.clone.is_mapped(), 'the completed flight sleeps off screen');
        check(notes.is_maximized() && !notes.minimized && calc.minimized, 'return to maximized window');
        notes.unmaximize();
        await sleep(650);
        await move(800, 350);
        down();
        await sleep(90);
        down(1);
        await sleep(70);
        up(1);
        await sleep(80);
        check(ext._drag && calc.minimized, 'another finger cannot end the active contact');
        const pulled = view.previews.get(calc);
        const touchWidth = pulled.frame.width;
        check(pulled.pressed && touchWidth < pulled.target.width,
            'touch shrinks the card without a preceding hover');
        slide(145, 380);
        await sleep(100);
        check(pulled.frame.width > touchWidth && pulled.frame.width < pulled.source.width,
            'finger drag gradually enlarges a card');
        slide(360, 320);
        await sleep(260);
        check(ext._drag?.moved && pulled.frame.width === pulled.source.width && pulled.frame.tilt === 0,
            'touch preview reaches window size before lifting the finger');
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
        slide(480, 180);
        await sleep(100);
        const dropFrame = view.previews.get(notes).frame;
        up();
        await sleep(70);
        check(view.previews.get(notes)?.frame.tilt === 0, 'a full-size drop does not turn again');
        await sleep(620);
        const dropped = notes.get_buffer_rect();
        const visible = notes.get_frame_rect();
        check(visible.x === 480 - 48 && visible.y === 180 - 24,
            'touch drop uses the upper-left anchor, excluding shadow margins');
        check(Math.hypot(dropped.x - dropFrame.x, dropped.y - dropFrame.y) < 2,
            'release keeps the preview position within the work area');
        check(!calc.minimized && !notes.minimized && !ext._drag && view.model.active.length === 2,
            'touch drag to join');
        await click(1210, 715);
        check(calc.minimized && notes.minimized, 'show desktop');
        await click(1210, 715);
        check(!calc.minimized && !notes.minimized, 'restore group');
        const topWindow = () => global.display.sort_windows_by_stacking([notes, calc]).at(-1);
        const topPreview = (front, back) => {
            const actors = view.container.get_children();
            const behind = actors.indexOf(view.previews.get(back)?.incoming);
            return behind >= 0 && actors.indexOf(view.previews.get(front)?.incoming) > behind;
        };
        await click(1210, 715);
        Main.activateWindow(calc);
        await sleep(140);
        check(topPreview(calc, notes) && topWindow() === calc,
            'Dock target is above restored siblings during group expansion');
        await sleep(500);
        check(global.display.focus_window === calc && topWindow() === calc && !notes.minimized,
            'Dock target stays on top after the group settles');
        await click(1210, 715);
        Main.activateWindow(calc);
        await sleep(110);
        Main.activateWindow(notes);
        await sleep(110);
        check(topPreview(notes, calc) && topWindow() === notes,
            'second Dock click raises the newly focused preview mid-flight');
        await sleep(440);
        check(global.display.focus_window === notes && topWindow() === notes,
            'last Dock click wins after expansion');
        const buffer = notes.get_buffer_rect();
        const {rect: before, x: grabX, y: grabY} = await startMove();
        const checkAnchor = label => {
            const [x, y] = global.get_pointer();
            const clone = ext._moving.preview.incoming;
            const [ok, u, v] = clone.transform_stage_point(x, y);
            check(ok && Math.hypot(u - (grabX - buffer.x), v - (grabY - buffer.y)) < 1,
                `pointer stays on the grabbed title-bar pixel ${label}`);
        };
        await move(280, 235, 180);
        check(ext._moving && !ext._moving.preview && notes.get_compositor_private().opacity === 255,
            'a multi-window stage stays full size away from the strip');
        await move(182, 235, 180);
        const midway = ext._moving?.preview?.frame.width;
        check(midway > view.layout.width && midway < before.width, 'title drag shrinks before release');
        check(ext._moving.preview.frame.tilt === 0, 'first part of the shrink stays flat');
        checkAnchor('midway');
        await move(151, 235, 120);
        const turning = ext._moving.preview.frame;
        check(turning.width < midway && turning.tilt > 0 && turning.tilt < 0.145,
            'title drag gradually turns near the strip');
        checkAnchor('while turning');
        await move(182, 235, 120);
        check(ext._moving.preview.frame.tilt === 0 && ext._moving.preview.frame.width === midway,
            'reversing the title drag retraces the flat frame');
        await move(grabX, grabY, 200);
        check(!ext._moving?.preview && notes.get_compositor_private().opacity === 255,
            'pulling back restores the real window while still dragging');
        await move(180, 240, 180);
        await move(0, 260, 450);
        check(ext._moving?.preview?.frame.width < midway && !Main.wm._tilePreview?.visible &&
            !notes.minimized, 'left edge reserves a card without showing half-screen tiling');
        checkAnchor('at the edge');
        // Exercise Steam's retained-frame path without an XWayland client.
        const retain = ext._retainFrame;
        let captureOpacity, content;
        ext._retainFrame = function (w, actor) {
            if (w !== notes)
                return retain.call(this, w, actor);
            captureOpacity = actor.opacity;
            content = actor.paint_to_content(null);
            this._watched.get(w).steamFrame = content;
        };
        press(false);
        await sleep(660);
        ext._retainFrame = retain;
        check(captureOpacity === 255, `drag release restores opacity before retaining the card (got ${captureOpacity})`);
        const droppedSurface = view.previews.get(notes).clone.get_first_child().get_first_child();
        check(content && droppedSurface.content === content, 'dropped card uses the retained window frame');
        check(notes.minimized && !calc.minimized && view.model.active[0] === calc &&
            !notes.maximized_vertically && !ext._moving &&
            view.model.recent[0].includes(notes), 'release at screen edge parks the dragged window');
        await click(50, Math.round(view.layout.y + view.layout.height / 2));
        check(!ext._watched.get(notes).steamFrame, 'restoring a dropped window releases its retained frame');
        const restored = notes.get_frame_rect();
        check(!notes.minimized && !notes.maximized_vertically && !notes.maximized_horizontally &&
            restored.width === before.width && restored.height === before.height &&
            restored.x === before.x && restored.y === before.y, 'restore original position and size after left drop');
        ext._settings.set_boolean('active', false);
        calc.minimize();
        await sleep(350);
        ext._settings.set_boolean('active', true);
        await sleep(500);
        check(ext._views.get(0).previews.get(calc)?.clone && calc.minimized,
            'windows minimized before enabling are available as cards');
        ext.expectTrayActivation(calc.get_gtk_unique_bus_name());
        global.display.emit('window-demands-attention', calc);
        ext._settings.set_boolean('active', false);
        await sleep(150);
        check(calc.minimized && !notes.minimized, 'disable cancels a pending tray lookup and preserves user minimization');

        calc.change_workspace_by_index(1, false);
        await sleep(250);
        ext._settings.set_boolean('active', true);
        await sleep(650);
        const neighbor = [...ext._idleViews.values()][0];
        check(neighbor?.previews.get(calc)?.clone.mapped && !neighbor.warmup && !neighbor.base.opacity &&
            calc.minimized && !notes.minimized && global.display.focus_window === notes,
        'a parked neighbor is prepared once without changing visibility or focus');
        calc.change_workspace_by_index(0, false);
        await sleep(350);
        check(!ext._idleViews.size && ext._views.get(0).previews.get(calc)?.clone.mapped,
            'moving a parked window invalidates its old strip');
        ext._settings.set_boolean('active', false);

        // The Dock activates the Meta.Window before the next focus sync.
        ext._settings.set_boolean('active', true);
        await sleep(550);
        const dockView = ext._views.get(0);
        const source = calc.get_compositor_private();
        const destination = calc.get_buffer_rect();
        // Stand in for the optional window decoration's cached texture.
        const effect = new Clutter.BrightnessContrastEffect();
        source.add_effect_with_name('window-decorations', effect);
        const redraw = source.queue_redraw;
        let refreshes = 0;
        source.queue_redraw = function () {
            refreshes++;
            return redraw.call(this);
        };
        let direct = false;
        let painted = false;
        let sample = null;
        let travel = null;
        let conflict = false;
        const paintId = global.stage.connect('before-paint', () => {
            if (calc.minimized || !dockView.previews.has(calc))
                return;
            painted = true;
            const incoming = dockView.previews.get(calc);
            if (incoming.incoming && incoming.flight?.phase < 1)
                direct ||= !incoming.incoming.get_last_child().get_effect('card-corners').get_enabled();
            const outgoing = dockView.previews.get(notes);
            if (!travel && incoming.flight && outgoing?.flight) {
                const ms = incoming.timeline.get_elapsed_time();
                const enter = incoming.flight.phase;
                const park = 1 - outgoing.flight.phase;
                if (sample && sample.ms < 100 && ms >= 100) {
                    const t = (100 - sample.ms) / (ms - sample.ms);
                    travel = [sample.enter + (enter - sample.enter) * t,
                        sample.park + (park - sample.park) * t];
                }
                sample = {ms, enter, park};
            }
            conflict ||= source.opacity !== 0 || source.scale_x !== 1 || source.scale_y !== 1 ||
                source.x !== destination.x || source.y !== destination.y;
        });
        Main.activateWindow(calc);
        await sleep(150);
        const incomingCard = dockView.previews.get(calc);
        check(incomingCard?.incoming && incomingCard.flight?.full.x === destination.x &&
            incomingCard.flight.full.y === destination.y, 'Dock activation expands toward the real window');
        await sleep(500);
        global.stage.disconnect(paintId);
        delete source.queue_redraw;
        source.remove_effect(effect);
        check(refreshes === 1 && direct, 'expansion refreshes the decorated source once and bypasses the mask before landing');
        check(travel && Math.abs(travel[0] - 0.525) < 0.02 &&
            Math.abs(travel[1] - 0.459) < 0.02 && travel[0] > travel[1],
            'expansion leads parking at the measured 100 ms mark');
        check(painted && !conflict, 'no native restore animation or first-frame flash during Dock activation');
        check(source.opacity === 255 && !dockView.previews.has(calc) && global.display.focus_window === calc,
            'Dock activation returns visibility and focus to the source');
        // Only a request from the process behind the clicked item may restore a card.
        const cancel = ext.expectTrayActivation(calc.get_gtk_unique_bus_name());
        global.display.emit('window-demands-attention', notes);
        await sleep(150);
        check(notes.minimized && global.display.focus_window === calc,
            'unrelated attention does not follow a tray click');
        ext.expectTrayActivation(notes.get_gtk_unique_bus_name());
        cancel();
        global.display.emit('window-demands-attention', notes);
        await sleep(650);
        check(!notes.minimized && global.display.focus_window === notes && !ext._trayAction,
            'failure of a previous tray action does not cancel the newer activation');
        notes.minimize();
        await sleep(650);
        const menuGrab = Main.pushModal(Main.panel, {actionMode: Shell.ActionMode.POPUP});
        try {
            check(notes.minimized && !ext._owned.has(notes), 'a manually minimized card retains its origin');
            ext.expectTrayActivation(notes.get_gtk_unique_bus_name());
            global.display.emit('window-demands-attention', notes);
            await sleep(2100);
            check(global.stage.is_grabbed && !notes.minimized && global.display.focus_window === notes &&
                !dockView.previews.has(notes), 'a tray request keeps a manually minimized card visible under the popup');
        } finally {
            Main.popModal(menuGrab);
        }
        Main.activateWindow(calc);
        await sleep(650);
        await pressCtrlT(Clutter.KEY_Super_L);
        check(calc.is_above() && !dockView.model.groupOf(calc), 'Ctrl+Super+T removes the window from its stage');
        await click(50, Math.round(dockView.layout.y + dockView.layout.height / 2));
        check(global.display.focus_window === notes && topWindow() === calc && !calc.minimized &&
            !dockView.previews.has(calc) && !ext._owned.has(calc),
        'a card takes focus without hiding the pinned window');
        Main.activateWindow(calc);
        await sleep(200);
        const currentStage = dockView.model.active;
        await pressCtrlT(Clutter.KEY_Super_L);
        check(!calc.is_above() && dockView.model.active === currentStage && currentStage[0] === calc &&
            currentStage.includes(notes) && !notes.minimized && !calc.minimized,
            'Ctrl+Super+T unpins into the current stage without hiding its members');
        notes.minimize();
        await sleep(650);
        // Select a card before the queued above notification updates the model.
        calc.make_above();
        ext._activate(dockView, notes);
        check(!calc.minimized && !dockView.previews.has(calc), 'an immediate card switch never parks a pinned window');
        await sleep(650);
        notes.minimize();
        await sleep(650);
        Main.activateWindow(calc);
        await sleep(200);
        calc.unmake_above();
        await sleep(200);
        check(dockView.model.active?.[0] === calc && notes.minimized && !calc.minimized,
            'unpinning on an empty desktop leaves the other cards parked');
        const pressTab = async modifier => {
            key(modifier, true);
            await sleep(50);
            key(Clutter.KEY_Tab, true);
            await sleep(40);
            key(Clutter.KEY_Tab, false);
            key(modifier, false);
        };
        const switchByTab = async (modifier, target, duration) => {
            await pressTab(modifier);
            for (let i = 0; i < 25 && !dockView.previews.get(target)?.incoming; i++)
                await sleep(15);
            check(dockView.previews.get(target)?.incoming &&
                [notes, calc].every(w => dockView.previews.get(w)?.timeline?.get_duration() === duration),
            `switcher uses ${duration} ms for both flights`);
            await sleep(duration + 200);
            check(global.display.focus_window === target && !dockView.previews.has(target),
                'the switcher leaves the selected window visible and focused');
        };
        // The tray keeps its grab while the window opened by the menu takes focus.
        const trayGrab = Main.pushModal(Main.panel, {actionMode: Shell.ActionMode.POPUP});
        try {
            ext.expectTrayActivation(notes.get_gtk_unique_bus_name());
            GLib.spawn_async(null, ['gnome-text-editor', '--new-window'], null, GLib.SpawnFlags.SEARCH_PATH, null);
            let opened;
            for (let i = 0; i < 40 && !opened; i++) {
                await sleep(100);
                opened = global.display.get_tab_list(Meta.TabList.NORMAL_ALL, null)
                    .find(w => w !== notes && w.get_pid() === notes.get_pid());
            }
            await sleep(650);
            check(opened && global.stage.is_grabbed && global.display.focus_window === opened &&
                dockView.model.active?.includes(opened) && calc.minimized && dockView.previews.has(calc),
            'the tray window takes the stage and parks the previous group before the popup closes');
            opened.delete(global.get_current_time());
        } finally {
            Main.popModal(trayGrab);
        }
        await sleep(400);
        Main.activateWindow(calc);
        await sleep(650);
        // An unrelated application must still wait for Mutter to transfer focus.
        const grab = Main.pushModal(Main.panel, {actionMode: Shell.ActionMode.POPUP});
        let other;
        try {
            ext.expectTrayActivation(calc.get_gtk_unique_bus_name());
            GLib.file_set_contents(dir + '/third', '');
            for (let i = 0; i < 60 && !other; i++) {
                await sleep(100);
                other = global.display.get_tab_list(Meta.TabList.NORMAL_ALL, null)
                    .find(w => w.get_wm_class()?.toLowerCase() === 'kitty');
            }
            check(other, 'third application ready for workspace switching');
            await move(700, 400, 650);
            check(global.stage.is_grabbed && global.display.focus_window !== other &&
                !other.minimized && !dockView.previews.has(other) && !calc.minimized,
            'a popup keeps its grab without parking the window opened under it');
        } finally {
            Main.popModal(grab);
        }
        await sleep(650);
        check(global.display.focus_window === other && dockView.model.active?.includes(other) &&
            !other.minimized, 'the queued window becomes active when the popup closes');
        ext._activate(dockView, null);
        await sleep(650);
        const centre = card => card.frame.y + card.frame.height / 2;
        const checkRecenter = async fromTop => {
            const cards = dockView.model.recent.map(group => dockView.previews.get(group[0]));
            const [outer, middle, selected] = fromTop ? cards.reverse() : cards;
            const direction = fromTop ? 'upward' : 'downward';
            const originY = centre(outer);
            const gap = centre(middle) - originY;
            const badgeOffset = middle.badge.get_transformed_position()[1] - centre(middle);
            let overlap = false;
            let drift = 0;
            let phaseError = 0;
            let accelerating = false;
            let settling = false;
            const recenter = global.stage.connect('before-paint', () => {
                if (selected.flight && outer.target) {
                    const phase = selected.flight.phase;
                    const travel = outer.target.y + outer.target.height / 2 - originY;
                    accelerating ||= phase > 0 && phase < 0.3;
                    settling ||= phase > 0.8 && phase < 1;
                    phaseError = Math.max(phaseError, Math.abs(centre(outer) - originY - travel * phase));
                }
                if (!outer.timeline || !middle.hovered)
                    return;
                overlap = true;
                drift = Math.max(drift, Math.abs(centre(middle) - centre(outer) - gap),
                    Math.abs(middle.badge.get_transformed_position()[1] - centre(middle) - badgeOffset));
            });
            // The middle slot moves under the pointer as three cards become two.
            await click(50, Math.round(centre(selected) - gap / 4));
            global.stage.disconnect(recenter);
            check(accelerating && settling && phaseError < 1 && (centre(outer) - originY) * gap > 0,
                direction + ' movement follows the clicked card through acceleration and settling');
            check(overlap && drift < 1, direction + ' movement keeps cards and badges aligned during hover');
            return middle;
        };
        await checkRecenter(true);
        await move(700, 400);
        ext._activate(dockView, null);
        await sleep(650);
        const second = await checkRecenter(false);
        // Switch into the second slot, then minimise while the outgoing
        // window is still shrinking and losing hover in that same slot.
        const outgoingWindow = dockView.model.active[0];
        await move(50, Math.round(centre(second)));
        press(true);
        await sleep(70);
        press(false);
        await sleep(150);
        await move(700, 400, 60);
        const redirected = dockView.previews.get(outgoingWindow);
        check(redirected?.flight && redirected.hoverTimeline, 'hover feedback overlaps the parking flight');
        dockView.model.active[0].minimize();
        await sleep(700);
        check(dockView.model.recent[2][0] === outgoingWindow &&
            Math.abs(centre(redirected) - (dockView.layout.y + 2.5 * dockView.layout.height)) < 1 &&
            Math.abs(redirected.badge.translation_y) < 1,
            'a rapid minimize leaves the outgoing card and icon in the new bottom slot');
        await move(700, 400);
        other.change_workspace_by_index(1, false);
        other.unminimize();
        await sleep(450);
        Main.activateWindow(notes);
        await sleep(680);
        Main.activateWindow(calc);
        await sleep(680);
        check(other.get_workspace().index() === 1 && !other.minimized && ext._owned.has(notes),
            'the recently used stage is parked while another workspace has a visible window');
        await switchByTab(Clutter.KEY_Alt_L, notes, 347);
        await switchByTab(Clutter.KEY_Alt_L, calc, 347);
        await switchByTab(Clutter.KEY_Super_L, notes, 520);
        await switchByTab(Clutter.KEY_Super_L, calc, 520);
        const animation = Main.wm._workspaceAnimation;
        const liveCard = dockView.previews.get(notes);
        const timer = (name, priority, ms) => {
            const record = {runs: 0};
            const id = GLib.timeout_add(priority, ms, () => {
                record.runs++;
                record.during = !!animation._switchData;
                return GLib.SOURCE_REMOVE;
            });
            GLib.Source.set_name_by_id(id, name);
            record.source = GLib.MainContext.default().find_source_by_id(id);
            record.due = record.source.get_ready_time();
            return record;
        };
        const gcName = '[gjs] Garbage Collection';
        const deferred = [
            timer(gcName, GLib.PRIORITY_LOW, 140),
            timer('[gnome-shell] _runAllDeferredWork', GLib.PRIORITY_DEFAULT, 150),
        ];
        const unchanged = [
            timer(gcName, GLib.PRIORITY_HIGH, 130),
            timer('unrelated', GLib.PRIORITY_LOW, 130),
        ];
        const later = timer(gcName + ' (Big Hammer)', GLib.PRIORITY_LOW, 510);
        const switchTo = async index => {
            global.workspace_manager.get_workspace_by_index(index).activate(global.get_current_time());
            await sleep(75);
            const groups = animation._switchData?.monitors[0]._workspaceGroups;
            const cards = i => groups?.find(g => g.workspace.index() === i)?._background.get_children()
                .find(a => a.name === 'stage-workspace-cards');
            const layer = cards(0);
            check(layer?.mapped && layer.source === dockView.layer && !layer.reactive &&
                liveCard.clone.mapped && liveCard.badge.opacity === 255 && !cards(1),
            'sliding to workspace ' + index + ' keeps only the correct cards and badges under its windows');
            if (index === 1) {
                check(later.source.get_ready_time() === later.due &&
                    unchanged.every(t => t.source.get_ready_time() === t.due),
                'unrelated, urgent and later timers keep their original deadlines');
                const deadlines = deferred.map(t => t.source.get_ready_time());
                ext._protectWorkspaceSwitch();
                await sleep(25);
                check(deferred.every((t, i) => deadlines[i] > t.due && deadlines[i] - t.due < 300000 &&
                    t.source.get_ready_time() === deadlines[i]),
                'an overlapping switch cannot postpone the same timer twice');
            }
            await sleep(300);
            check(!ext._workspaceLayers.size && notes.minimized && !calc.minimized && !other.minimized,
                'switching removes temporary layers without changing minimized windows');
            if (index === 1) {
                const picked = global.stage.get_actor_at_pos(Clutter.PickMode.REACTIVE, 50, 410);
                check(!dockView.base.opacity && !dockView.base.contains(picked),
                    'retained cards on another workspace neither paint nor intercept clicks');
            }
        };
        await switchTo(1);
        await switchTo(0);
        check([...deferred, later].every(t => t.runs === 1 && !t.during) &&
            unchanged.every(t => t.runs === 1 && t.during),
        'maintenance runs once after landing, including a timer discovered on the previous switch');
        check(ext._views.get(0).previews.get(notes) === liveCard && liveCard.clone.mapped &&
            ext._views.get(0).buttons[0].get_first_child().opacity === 255,
        'the destination strip takes over without replaying the badge fade');
        other.delete(global.get_current_time());
        await sleep(450);
        const activeGroup = dockView.model.active;
        Main.overview.show();
        await sleep(550);
        check(!ext._views.size && !ext._idleViews.size, 'overview releases active and retained strips');
        Main.overview.hide();
        for (let i = 0; i < 60 && !ext._views.size; i++)
            await sleep(20);
        const returned = ext._views.get(0);
        check(returned?.layer.translation_x < 0 &&
            returned.layer.get_transition('translation-x')?.get_progress_mode() === mode.EASE_OUT_QUART,
            'returning from overview slides cards in from the left');
        await sleep(350);
        check(returned.layer.translation_x === 0 && returned.model.active === activeGroup &&
            returned.previews.get(notes)?.clone.is_mapped(), 'overview keeps the active stage and restores its cards');
        const selectInOverview = async (target, previous, selected) => {
            Main.overview.show();
            await sleep(550);
            const card = findPreview(Main.layoutManager.overviewGroup, target);
            check(card, 'overview shows the requested window');
            const [x, y] = card.get_transformed_position();
            const [width, height] = card.get_transformed_size();
            let prepared = false;
            const hiding = Main.overview.connect('hiding', () => {
                prepared = previous.every(w => w.minimized) && selected.every(w => !w.minimized);
            });
            let sliding = false;
            let secondFlight = false;
            const paint = global.stage.connect('before-paint', () => {
                const v = ext._views.get(0);
                if (!v)
                    return;
                sliding ||= v.layer.translation_x < 0;
                secondFlight ||= [...v.previews.values()].some(p => p.flight || p.incoming);
            });
            await click(Math.round(x + width / 2), Math.round(y + height / 2));
            global.stage.disconnect(paint);
            Main.overview.disconnect(hiding);
            check(prepared && global.display.focus_window === target &&
                ext._views.get(0)?.model.active[0] === target,
                'overview selects the full group before the workspace zooms back');
            check(sliding && !secondFlight, 'overview reveals cards without replaying the window flight');
        };
        await selectInOverview(notes, [calc], [notes]);
        ext._settings.set_boolean('active', false);

        // Use three slots to catch unintended movement of neighbouring cards.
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
        let stacks = ext._views.get(0);
        const editors = stacks.model.groupOf(notes);
        check(editors.length === 3, 'group editor windows by app');
        if (stacks.model.active !== editors)
            await click(50, 410);
        const front = editors[0];
        let lastY, landingDelta;
        const trackBadge = global.stage.connect('before-paint', () => {
            const p = stacks.previews.get(front);
            if (!p?.badge || !p.hovered)
                return;
            const y = p.badge.get_transformed_position()[1];
            if (p.flight)
                lastY = y;
            else if (lastY !== undefined)
                landingDelta ??= Math.abs(y - lastY);
        });
        await click(50, 410);
        global.stage.disconnect(trackBadge);
        check(landingDelta < 1, 'hovered three-window badge lands without a vertical jump');
        check(stacks.model.active[0] === calc, 'switch from editors to calculator');
        await move(50, 410, 220);
        press(true);
        await sleep(160);
        check(editors.every(w => stacks.previews.get(w).pressed && w.minimized),
            'mouse press affects the whole stack before activation');
        ext._cancelDrag();
        press(false);
        await sleep(240);
        check(editors.every(w => !stacks.previews.get(w).pressed && w.minimized) &&
            stacks.model.active[0] === calc, 'cancelling a press restores the stack without switching');
        ext.expectTrayActivation(editors[0].get_gtk_unique_bus_name());
        global.display.emit('window-demands-attention', editors[0]);
        await sleep(150);
        check(editors.every(w => w.minimized) && global.display.focus_window === calc,
            'a tray request cannot identify a specific window in a multi-window process');
        await selectInOverview(editors[1], [calc], editors);
        await selectInOverview(calc, editors, [calc]);
        stacks = ext._views.get(0);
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
        // Like a browser picture-in-picture window with its siblings parked.
        Main.activateWindow(chosen);
        await sleep(150);
        await pressCtrlT(Clutter.KEY_Super_L);
        const foregroundGroup = stacks.model.active;
        check(chosen.is_above() && foregroundGroup.length === 1 && foregroundGroup[0] === calc,
            'pinning a window leaves the other stage members visible');
        await pressTab(Clutter.KEY_Alt_L);
        await sleep(250);
        check(global.display.focus_window === calc, 'Alt+Tab can leave a focused pinned window');
        await pressTab(Clutter.KEY_Alt_L);
        await sleep(550);
        check(stacks.model.active === editors && editors.includes(global.display.focus_window) &&
            chosen.is_above() && !chosen.minimized, 'quick Alt+Tab restores the app card instead of refocusing the pin');
        await pressTab(Clutter.KEY_Alt_L);
        await sleep(550);
        check(global.display.focus_window === calc && stacks.model.active === foregroundGroup,
            'the next quick Alt+Tab switches back to the previous stage');
        Main.activateWindow(chosen);
        await sleep(150);
        let wokeSibling = false;
        const watches = editors.map(w => [w, w.connect('notify::minimized', () => {
            wokeSibling ||= !w.minimized;
        })]);
        await pressCtrlT(Clutter.KEY_Super_L);
        for (const [w, id] of watches)
            w.disconnect(id);
        check(!chosen.is_above() && stacks.model.active === foregroundGroup && foregroundGroup[0] === chosen &&
            !calc.minimized && !wokeSibling && editors.length === 2 && stacks.model.recent[0] === editors,
            'unpinning never wakes the background card of the same application');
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
        // The previous stage will occupy the clicked slot, not the top slot.
        const next = reopened.model.active;
        const index = 2;
        const closing = reopened.model.recent[index][0];
        await move(50, Math.round(reopened.layout.y + (index + 0.5) * reopened.layout.height));
        press(true);
        await sleep(60);
        press(false);
        await sleep(100);
        check(reopened.previews.get(closing)?.incoming && reopened.model.recent[index] === next,
            'the previous stage is in the third slot during expansion');
        closing.delete(global.get_current_time());
        await sleep(250);
        check(reopened.model.active === next && reopened.previews.get(next[0])?.incoming,
            'closing during expansion returns to the previous stage in the third slot');
        await sleep(600);
        check(!next[0].minimized && global.display.focus_window === next[0],
            'the next stage receives keyboard focus');
        check(!ext._owned.has(closing) && !ext._watched.has(closing) && !reopened.previews.has(closing) &&
            reopened.container.get_n_children() === 0 && reopened.base.get_n_children() === 1, 'close during animation removes both overlays');
        const foreground = next[0];
        const parked = reopened.model.recent;
        await move(700, 400);
        foreground.move_frame(true, 0, foreground.get_frame_rect().y);
        await sleep(450);
        check(reopened.collapsed, 'the foreground window hides the strip before minimizing');
        const origin = foreground.get_buffer_rect();
        let firstPaint = null;
        let missed = false;
        let maxError = 0;
        const parkingPaint = global.stage.connect('before-paint', () => {
            if (!foreground.minimized)
                return;
            const preview = reopened.previews.get(foreground);
            if (!preview?.clone?.mapped) {
                missed = true;
                return;
            }
            const [x, y] = preview.clone.get_transformed_position();
            firstPaint ??= [x, y];
            maxError = Math.max(maxError, Math.abs(x - preview.frame.x));
        });
        foreground.minimize();
        await sleep(280);
        global.stage.disconnect(parkingPaint);
        check(!missed && firstPaint && Math.abs(firstPaint[0] - origin.x) < 1 &&
            Math.abs(firstPaint[1] - origin.y) < 1, 'minimize paints the clone at the window origin on the first frame');
        check(maxError < 1, 'the strip slide never displaces the parking flight');
        check(reopened.previews.get(foreground)?.timeline?.get_duration() === 520 &&
            reopened.previews.get(foreground).flight && !reopened.model.active &&
            parked.every(group => group[0].minimized && !reopened.previews.get(group[0])?.incoming),
            'manual minimize flies to the strip without opening another card');
        await sleep(330);
        check(!reopened.model.active && reopened.model.recent[0] === next &&
            parked.every((group, i) => reopened.model.recent[i + 1] === group &&
                group[0].minimized && global.display.focus_window !== group[0]),
            'desktop stays clear and the other cards keep their order and stay unfocused');
        await click(50, Math.round(reopened.layout.y + reopened.layout.height / 2));
        check(!foreground.minimized && global.display.focus_window === foreground,
            'click restores a manually minimized window');
        await sleep(550);
        const restoredGroup = reopened.model.active;
        const sibling = reopened.model.recent[0][0];
        ext._activate(reopened, sibling, true);
        await sleep(600);
        sibling.minimize();
        await sleep(600);
        check(reopened.model.active === restoredGroup && !foreground.minimized &&
            reopened.model.recent[0][0] === sibling && reopened.previews.get(sibling)?.clone,
            'minimizing one member parks it without switching groups');
        ext._activate(reopened, sibling, true);
        await sleep(600);
        const remaining = reopened.model.recent[0];
        sibling.delete(global.get_current_time());
        await sleep(650);
        check(reopened.model.active === restoredGroup && restoredGroup.length === 1 && !foreground.minimized &&
            remaining[0].minimized, 'closing one member keeps the rest of the stage visible');
        foreground.delete(global.get_current_time());
        await sleep(800);
        check(reopened.model.active === remaining && !remaining[0].minimized &&
            global.display.focus_window === remaining[0], 'closing a settled stage reveals the final card');
        remaining[0].minimize();
        await sleep(550);
        check(!reopened.model.active && reopened.buttons.length === 1 &&
            reopened.previews.get(remaining[0])?.clone, 'last window stays accessible on the strip');
        await click(50, 410);
        check(!remaining[0].minimized, 'last card can be restored');
        remaining[0].delete(global.get_current_time());
        await sleep(500);
        check(!ext._views.size, 'closing the final stage leaves the desktop clear');
        ext._settings.set_boolean('active', false);
    }
}
