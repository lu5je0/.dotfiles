import test from 'node:test';
import assert from 'node:assert/strict';
import {CARD_MS, cardMotion, FLIGHT_MS, Stages, SwitchHistory, strip, thumbnail, cardRadius, hoverFrame, pressedFrame, projection, interpolate,
    flightFrame, flightProgress, dragAnchor, dragFrame, pullFrame, pullOffset, shouldLift, liftProgress, pastStrip} from '../model.js';
const app = w => w[0];

test('the switcher interleaves stage cards with visible windows and respects manual minimize', () => {
    const history = new SwitchHistory();
    const window = (time, minimized) => ({get_user_time: () => time, minimized});
    const game = window(2, false);
    const kitty = window(3, true);
    const chrome = window(1, false);
    const manual = window(4, true);
    const cards = new Set([kitty]);
    const sorted = () => [game, chrome, manual, kitty].sort((a, b) => history.compare(a, b, cards));
    assert.deepEqual(sorted(), [kitty, game, chrome, manual]);
    for (const w of [game, manual, kitty, chrome])
        history.focus(w);
    assert.deepEqual(sorted(), [chrome, kitty, game, manual]);
    history.focus(game);
    assert.deepEqual(sorted(), [game, chrome, kitty, manual]);
});

test('app switching prefers a stage over an unfocused pin but keeps pins selectable', () => {
    const history = new SwitchHistory();
    const current = {name: 'current', minimized: false};
    const last = {name: 'last', minimized: true};
    const manual = {name: 'manual', minimized: true};
    const pip = {name: 'pip', minimized: false};
    const parked = new Set([last]);
    for (const w of [last, manual, pip, current])
        history.focus(w);
    const order = defer => [pip, manual, current, last].sort((a, b) => history.compare(a, b, parked, defer));
    assert.deepEqual(order(w => w === pip), [current, last, pip, manual]);
    assert.deepEqual(order(null), [current, pip, last, manual]);
    history.focus(pip);
    assert.equal(order(() => false)[0], pip);
});

test('successive closes return to visited stages regardless of slot order', () => {
    const history = new SwitchHistory();
    const model = new Stages();
    const windows = [1, 2, 3, 4, 5].map(id => ({id, minimized: true, get_user_time: () => id}));
    const [first, untouched, second, last, sibling] = windows;
    const parked = new Set(windows);
    const appId = win => win === sibling ? second.id : win.id;
    for (const w of [first, second, last]) {
        history.focus(w);
        model.sync(windows, w, appId, true);
    }
    const close = expected => {
        windows.splice(windows.indexOf(model.active[0]), 1);
        model.sync(windows, null, appId, true);
        const slots = [...model.groups];
        const next = model.active ?? history.previousStage(model.groups, parked);
        assert.deepEqual(model.groups, slots);
        assert.deepEqual(next, expected);
        model.select(next);
    };
    assert.deepEqual(model.recent, [[untouched], [first], [second, sibling]]);
    close([second, sibling]);
    close([sibling]);
    close([first]);
});

test('return after close prefers stage cards over manual minimizes, then falls back to user time', () => {
    const history = new SwitchHistory();
    const [old, newer, manual] = [1, 2, 3].map(time => ({minimized: true, get_user_time: () => time}));
    history.focus(manual);
    const cards = new Set([old, newer]);
    assert.deepEqual(history.previousStage([[manual], [old], [newer]], cards), [newer]);
    assert.deepEqual(history.previousStage([[manual]], cards), [manual]);
    assert.equal(history.previousStage([], cards), null);
});

test('the old group takes the selected slot, independent of tab-list order', () => {
    const model = new Stages();
    model.sync(['a1', 'b', 'a2', 'c'], 'a2', app, true);
    assert.deepEqual(model.active, ['a2', 'a1']);
    model.sync(['b', 'a1', 'a2', 'c'], 'c', app, true);
    assert.deepEqual(model.recent, [['b'], ['a2', 'a1']]);
    model.sync(['a1', 'b', 'c'], null, app, true);
    assert.deepEqual(model.active, ['c']);
    assert.deepEqual(model.recent, [['b'], ['a1']]);
    model.select(model.recent[1]);
    assert.deepEqual(model.recent, [['b'], ['c']]);
});

test('a middle-clicked window joins the stage without restoring its app siblings', () => {
    for (const groupApps of [true, false]) {
        const model = new Stages();
        model.sync(['a', 'b1', 'c'], 'a', app, groupApps);
        model.join('c');
        const windows = ['b2', 'c', 'a', 'b1'];
        model.sync(windows, 'b2', app, groupApps, 'b2');
        assert.deepEqual(model.active, ['b2', 'c', 'a']);
        assert.deepEqual(model.recent, [['b1']]);
        model.sync(windows, 'b2', app, groupApps);
        assert.deepEqual(model.active, ['b2', 'c', 'a']);
        model.sync(['c', 'a', 'b1'], 'c', app, groupApps);
        assert.deepEqual(model.active, ['c', 'a']);
        model.sync(windows, 'b2', app, groupApps);
        assert.deepEqual(model.active, groupApps ? ['b2', 'b1'] : ['b2']);
    }
});

test('unpin joins the current stage before app grouping and only affects the returning window', () => {
    for (const groupApps of [false, true]) {
        const model = new Stages();
        const card = {app: 'chrome', minimized: true};
        const pip = {app: 'chrome', minimized: false};
        const work = {app: 'work', minimized: false};
        const appId = w => w.app;
        model.sync([card, work], work, appId, groupApps);
        const background = model.groupOf(card);
        const foreground = model.active;
        model.unpin(pip);
        model.sync([pip, card, work], pip, appId, groupApps);
        assert.equal(model.active, foreground);
        assert.deepEqual(model.active, [pip, work]);
        assert.equal(model.recent[0], background);
        assert.deepEqual(background, [card]);
        model.sync([card, work, pip], work, appId, groupApps);
        assert.deepEqual(model.active, [work, pip]);
    }
});

test('unpin without a stage creates one without waking an existing app stack', () => {
    const model = new Stages();
    const card = {minimized: true};
    const pip = {minimized: false};
    const chrome = () => 'chrome';
    model.sync([card], null, chrome, true);
    model.unpin(pip);
    model.sync([card, pip], pip, chrome, true);
    assert.deepEqual(model.active, [pip]);
    assert.deepEqual(model.recent, [[card]]);
});

test('a middle click cannot join an existing window or a vanished stage', () => {
    const model = new Stages();
    model.sync(['a', 'b'], 'a', app, false);
    model.sync(['a', 'b'], 'b', app, false, 'b');
    assert.deepEqual(model.active, ['b']);
    model.sync(['a', 'c'], 'c', app, false, 'c');
    assert.deepEqual(model.active, ['c']);
    assert.deepEqual(model.recent, [['a']]);
});

test('drag, switch and detach keep manual groups across sync', () => {
    const model = new Stages();
    const windows = ['a1', 'b', 'a2', 'c'];
    model.sync(windows, 'a1', app, true);
    model.join('b');
    model.sync(windows, 'c', app, true);
    assert.deepEqual(model.recent, [['b', 'a1', 'a2']]);
    model.select(model.groupOf('b'));
    model.separate('a1');
    model.sync(windows, 'a2', app, true);
    assert.deepEqual(model.active, ['a2', 'b']);
    assert.deepEqual(model.recent, [['a1'], ['c']]);
    model.sync(['c'], 'c', app, true);
    assert.deepEqual(model.groups, [['c']]);
});

test('single-window mode allows manual grouping and independent workspaces', () => {
    const one = new Stages();
    const two = new Stages();
    for (const state of [one, two])
        state.sync(['a1', 'a2'], 'a1', app, false);
    one.join('a2');
    assert.deepEqual(one.active, ['a2', 'a1']);
    assert.deepEqual(two.recent, [['a2']]);
    assert.equal(one.canSeparate('a1'), true);
    assert.equal(two.canSeparate('a1'), false);
    two.separate('a1');
    assert.deepEqual(two.active, ['a1']);
    assert.deepEqual(two.recent, [['a2']]);
    one.sync(['a1'], 'a1', app, false);
    assert.equal(one.canSeparate('a1'), false);
});

test('clicking the wallpaper keeps the previous group first until restored', () => {
    const model = new Stages();
    const a = {minimized: false};
    const b = {minimized: true};
    model.sync([a, b], a, app, false);
    model.select(null);
    a.minimized = true;
    model.sync([b, a], null, app, false);
    assert.equal(model.active, null);
    assert.equal(model.recent[0][0], a);
    model.sync([], null, app, false);
    assert.deepEqual(model.groups, []);
});

test('pre-minimized windows stay on cards even when the same app has focus', () => {
    const a = {minimized: false};
    const b = {minimized: true};
    for (const windows of [[a, b], [b, a]]) {
        const model = new Stages();
        model.sync(windows, a, () => 'editor', true);
        assert.deepEqual(model.active, [a]);
        assert.deepEqual(model.recent, [[b]]);
    }
});

test('minimize parks one member or the whole stage without opening another card', () => {
    const model = new Stages();
    model.sync(['a1', 'a2', 'b'], 'a1', app, true);
    model.parkMinimized(['a1']);
    assert.deepEqual(model.active, ['a2']);
    assert.deepEqual(model.recent, [['a1'], ['b']]);
    model.join('a1');
    model.parkMinimized(['a1', 'a2']);
    assert.equal(model.active, null);
    assert.deepEqual(model.recent, [['a1', 'a2'], ['b']]);
    model.sync(['b'], 'b', app, true);
    model.parkMinimized(['b']);
    assert.equal(model.active, null);
    assert.deepEqual(model.recent, [['b']]);
});

test('pull one window out of a stack and return it to the same app', () => {
    const model = new Stages();
    const windows = ['b', 'a1', 'a2', 'a3', 'c'];
    model.sync(windows, 'b', app, true);
    const stack = model.groupOf('a1');
    model.join('a2');
    model.sync(windows, 'a2', app, true);
    assert.deepEqual(model.active, ['a2', 'b']);
    assert.deepEqual(model.recent, [['a1', 'a3'], ['c']]);
    assert.equal(model.returnStack('a2'), stack);
    model.separate('a2');
    assert.deepEqual(model.active, ['b']);
    assert.deepEqual(model.recent, [['a2', 'a1', 'a3'], ['c']]);
    model.select(null);
    model.join('a1');
    assert.deepEqual(model.active, ['a1']);
    assert.deepEqual(model.recent, [['b'], ['a2', 'a3'], ['c']]);
});

test('strip adapts to available height and stays centered', () => {
    for (const width of [800, 1280, 1920, 2560]) {
        const area = {x: -width, y: 32, width, height: width * 0.625};
        const layout = strip(area, 12);
        assert.equal(layout.slots, width === 800 ? 3 : width === 1280 ? 4 : 6);
        assert.ok(layout.y >= area.y && layout.y + layout.height * layout.slots <= area.y + area.height);
        for (const rect of [{width: 240, height: 680}, {width: 1440, height: 390}]) {
            for (let i = 0; i < layout.slots; i++) {
                const t = thumbnail(layout, i, 0, rect);
                assert.ok(t.x >= area.x && t.x + t.width <= area.x + layout.width);
                assert.ok(t.y >= layout.y + layout.height * i);
                assert.ok(t.y + t.height <= layout.y + layout.height * (i + 1));
            }
        }
    }
});

function point(m, x, y) {
    const w = x * m[3] + m[15];
    return [(x * m[0] + m[12]) / w, (x * m[1] + y * m[5] + m[13]) / w];
}

test('perspective matches the reference with a shared horizon and taller left edges', () => {
    const layout = strip({x: 0, y: 32, width: 1440, height: 868}, 2);
    const rect = {width: 1080, height: 680};
    for (const i of [0, 1]) {
        const t = thumbnail(layout, i, 0, rect);
        const m = projection(t, rect.width, rect.height);
        const [x, top] = point(m, rect.width, 0);
        const [, bottom] = point(m, rect.width, rect.height);
        assert.equal(t.x, 16);
        assert.ok(Math.abs(x - 142) < 1);
        assert.ok(Math.abs((bottom - top) / t.height - 0.886) < 0.005);
        assert.ok(i ? bottom < t.y + t.height : top > t.y);
    }
});

test('the projected card follows both window size and aspect ratio', () => {
    const layout = strip({x: 0, y: 32, width: 1440, height: 868}, 4);
    for (const [width, height, near, span, tilt] of [
        [1080, 680, 121, 126, 0.128], [440, 710, 130, 55, 0.055],
        [440, 420, 95, 67, 0.071], [900, 500, 93, 111, 0.114],
        [900, 570, 101, 107, 0.109], [900, 710, 128, 107, 0.110],
        [1120, 330, 76, 162, 0.172],
    ]) {
        const card = thumbnail(layout, 0, 0, {width, height});
        assert.ok(Math.abs(card.width - span) < 2);
        assert.ok(Math.abs(card.height - near) < 3);
        assert.ok(Math.abs(card.height / (1 + card.tilt) - card.height / (1 + tilt)) < 0.75);
    }
});

test('edge overlay has level edges, shared left alignment and natural window proportions', () => {
    const layout = strip({x: 0, y: 0, width: 1920, height: 1050}, 2, true);
    for (const [i, width] of [538, 585].entries()) {
        const t = thumbnail(layout, i, 0, {width, height: 320});
        assert.equal(t.x, 16);
        assert.ok(Math.abs(t.y - (350 + i * 190)) < 1);
        assert.ok(Math.abs(t.height - 160) < 1);
        assert.ok(Math.abs(t.width - width / 2) < 1);
        for (const frame of [t, hoverFrame(t)]) {
            const m = projection(frame, width, 320);
            assert.equal(point(m, 0, 0)[1], point(m, width, 0)[1]);
            assert.equal(point(m, 0, 320)[1], point(m, width, 320)[1]);
            assert.ok(Math.abs(m[0] - m[5]) < 1e-6);
        }
    }
});

test('card corners follow the visible short edge across orientations and hover', () => {
    const base = {width: 180, height: 130, y: 0};
    const hover = hoverFrame(base);
    const radius = cardRadius(base.width, base.height);
    assert.ok(Math.abs(radius - 9.1) < 1e-6);
    assert.equal(cardRadius(base.height, base.width), radius);
    assert.ok(Math.abs(cardRadius(hover.width, hover.height) - radius * 1.08) < 1e-6);
    assert.equal(cardRadius(64, 120), 7);
    assert.equal(cardRadius(210, 160), 11);
    assert.equal(cardRadius(10, 150), 5);
});

test('card width and brightness follow separate macOS measurements', () => {
    for (const curve of Object.values(cardMotion)) {
        assert.equal(curve(0), 0);
        for (let t = 1; t <= CARD_MS; t++)
            assert.ok(curve(t) > curve(t - 1));
        assert.equal(curve(CARD_MS + 10), 1);
    }
    // Normalized edge travel and green-channel changes at 60 Hz.
    for (const [ms, grow, brighten, shrink, dim, press] of [
        [100, 0.15, 0.24, 0.20, 0.32, 0.20],
        [150, 0.45, 0.54, 0.52, 0.58, 0.49],
        [200, 0.69, 0.73, 0.75, 0.76, 0.71],
        [250, 0.85, 0.86, 0.88, 0.89, 0.85],
    ]) {
        for (const [name, value] of Object.entries({grow, brighten, shrink, dim, press}))
            assert.ok(Math.abs(cardMotion[name](ms) - value) < 0.04, name);
    }
});

test('press shrinks from the visible size around the card centre without changing perspective', () => {
    for (const flat of [false, true]) {
        const layout = strip({x: -1280, y: 32, width: 1280, height: 768}, 3, flat);
        const card = thumbnail(layout, 0, 0, {width: 860, height: 600});
        for (const start of [card, interpolate(card, hoverFrame(card), 0.2), hoverFrame(card)]) {
            const pressed = pressedFrame(start);
            assert.ok(Math.abs(pressed.width / start.width - 0.92) < 0.001);
            assert.ok(Math.abs(pressed.height / start.height - pressed.width / start.width) < 1e-6);
            assert.ok(Math.abs(pressed.x + pressed.width / 2 - start.x - start.width / 2) < 1e-6);
            assert.ok(Math.abs(pressed.y + pressed.height / 2 - start.y - start.height / 2) < 1e-6);
            assert.equal(pressed.tilt, start.tilt);
            assert.equal(pressed.horizon, start.horizon);
        }
    }
});

test('hover preserves the centre and perspective without accumulating scale', () => {
    const layout = strip({x: -1280, y: 32, width: 1280, height: 768}, 3);
    const base = thumbnail(layout, 0, 0, {width: 860, height: 600});
    const hovered = hoverFrame(base);
    assert.ok(Math.abs(hovered.x + hovered.width / 2 - (base.x + base.width / 2)) < 1e-9);
    assert.ok(Math.abs(hovered.y + hovered.height / 2 - (base.y + base.height / 2)) < 1e-9);
    assert.equal(hovered.tilt, base.tilt);
    assert.equal(hovered.horizon, base.horizon);
    assert.equal(hovered.width, base.width * 1.08);
    assert.equal(hovered.height, base.height * 1.08);
    assert.deepEqual(hoverFrame(base), hovered);
});

test('animation endpoints and reversing in flight preserve the projected frame', () => {
    const full = {x: 0, y: 0, width: 800, height: 600, tilt: 0, horizon: 300};
    const small = thumbnail(strip(full, 3), 1, 0, full);
    const middle = interpolate(full, small, 0.4);
    assert.deepEqual(interpolate(middle, full, 0), middle);
    assert.deepEqual(point(projection(full, 800, 600), 800, 600), [800, 600]);
    for (const k of Object.keys(full))
        assert.ok(Math.abs(interpolate(middle, full, 1)[k] - full[k]) < 1e-6);
});

test('right-edge travel follows the recorded macOS switch in both directions', () => {
    // Median of five switches. The expanding window occludes the other
    // right edge between 100 and 283 ms.
    for (const [ms, enter, park] of [
        [17, 0.035, 0.027], [50, 0.221, 0.176], [100, 0.525, 0.459],
        [150, 0.740], [200, 0.865], [300, 0.967, 0.954], [400, 0.993, 0.988],
    ]) {
        assert.ok(Math.abs(flightProgress(ms, true) - enter) < 0.006);
        if (park !== undefined)
            assert.ok(Math.abs(flightProgress(ms, false) - park) < 0.006);
    }
    for (const entering of [false, true]) {
        assert.equal(flightProgress(0, entering), 0);
        for (let ms = 1; ms <= FLIGHT_MS; ms++)
            assert.ok(flightProgress(ms, entering) > flightProgress(ms - 1, entering));
        assert.equal(flightProgress(FLIGHT_MS + 10, entering), 1);
    }
});

test('the window turns in depth while its right edge keeps advancing', () => {
    const full = {x: 51, y: 20, width: 1177, height: 700, tilt: 0, horizon: 370};
    const card = thumbnail(strip({x: 0, y: 20, width: 1280, height: 700}, 2), 0, 0, full);
    assert.deepEqual(flightFrame(card, full, 0), card);
    assert.deepEqual(flightFrame(full, full, 1), full);
    for (let i = 1; i < 100; i++) {
        const phase = i / 100;
        const base = interpolate(card, full, phase);
        const frame = flightFrame(base, full, phase);
        assert.ok(frame.width > 0 && frame.height > card.height && frame.height < full.height && frame.tilt > base.tilt);
        assert.ok(Math.abs(frame.x + frame.width - base.x - base.width) < 1e-6);
    }
    // Medians for a 1080 × 680 window, grouped by right-edge progress.
    for (const [phase, inset, height, tilt] of [
        [0.1, 0.035, -0.010, 0.174], [0.3, 0.087, -0.014, 0.244],
        [0.5, 0.103, 0.002, 0.278], [0.7, 0.079, 0.024, 0.236],
        [0.9, 0.026, 0.025, 0.104],
    ]) {
        const base = interpolate(card, full, phase);
        const frame = flightFrame(base, full, phase);
        assert.ok(Math.abs((frame.x - base.x) / full.width - inset) < 0.008);
        assert.ok(Math.abs((frame.height - base.height) / full.height - height) < 0.006);
        assert.ok(Math.abs(frame.tilt - tilt) < 0.018);
    }
});

test('clicks ease out of the pressed frame without changing Dock activation', () => {
    for (const entering of [true, false]) {
        assert.equal(flightProgress(0, entering, true), 0);
        for (let ms = 1; ms <= FLIGHT_MS; ms++)
            assert.ok(flightProgress(ms, entering, true) > flightProgress(ms - 1, entering, true));
        assert.equal(flightProgress(FLIGHT_MS, entering, true), 1);
        assert.ok(flightProgress(90, entering, true) < flightProgress(90, entering));
    }
    // Measured from mouse-up, allowing one compositor tick before drawing.
    for (const [ms, progress] of [[100, 0.33], [129, 0.50], [200, 0.79], [300, 0.945]])
        assert.ok(Math.abs(flightProgress(ms - 11, true, true) - progress) < 0.025);
});

test('click cancellation, lift and drop use separate thresholds', () => {
    const layout = strip({x: 0, y: 0, width: 1440, height: 900}, 4);
    for (const [dx, dy] of [[66, 0], [0, 49], [39, 20]])
        assert.equal(shouldLift(dx, dy, layout), false);
    for (const [dx, dy] of [[78, 0], [0, -56], [58, -30]])
        assert.equal(shouldLift(dx, dy, layout), true);
    assert.equal(pastStrip(220, layout, false), false);
    assert.equal(pastStrip(227, layout, false), true);
    assert.equal(pastStrip(181, layout, true), true);
    assert.equal(pastStrip(-1255, {...layout, x: -1440, flat: true}, false), true);
    assert.equal(liftProgress(0), 0);
    assert.equal(liftProgress(1), 1);
    for (let i = 1; i <= 100; i++)
        assert.ok(liftProgress(i / 100) > liftProgress((i - 1) / 100));
});

test('pull size follows measured horizontal travel from three different grab points', () => {
    const layout = strip({x: 0, y: 0, width: 1440, height: 900}, 4);
    const full = {x: 227, y: 108, width: 1080, height: 682, tilt: 0, horizon: 449};
    const card = pressedFrame(thumbnail(layout, 0, 0, full));
    for (const [startX, x, width] of [
        [45, 135, 843], [45, 156, 997], [45, 178, 1080],
        [78, 109, 420], [78, 132, 588], [78, 180, 941],
        [112, 135, 369], [112, 178, 679], [112, 201, 848],
    ]) {
        const anchor = {startX, startY: 727, u: 48 / 1080, v: 24 / 682};
        const frame = pullFrame(full, card, x, 170, anchor, layout);
        assert.ok(Math.abs(frame.width - width) < 20, `width at ${startX} → ${x}: ${frame.width}`);
    }
});

test('all press positions converge on the upper-left anchor and reverse to the original card', () => {
    for (const flat of [true, false]) {
        const layout = strip({x: -1280, y: 32, width: 1280, height: 768}, 3, flat);
        const full = {x: -1000, y: 80, width: 900, height: 600, tilt: 0, horizon: 380};
        const card = thumbnail(layout, 0, 0, full);
        const offset = pullOffset(full);
        assert.deepEqual(offset, {x: 48, y: 24});
        const u = offset.x / full.width;
        const v = offset.y / full.height;
        for (const [pressU, pressV] of [[0, 0], [0.23, 0.89], [1, 0], [1, 1]]) {
            const [startX, startY] = point(projection(card, 1, 1), pressU, pressV);
            const at = t => {
                const x = startX + (flat ? layout.width : layout.cardWidth) * 0.75 * t;
                const y = startY + t * 140;
                const frame = pullFrame(full, card, x, y, {u, v, startX, startY}, layout);
                if (t >= 0.5) {
                    const [px, py] = point(projection(frame, 1, 1), u, v);
                    assert.ok(Math.hypot(px - x, py - y) < 1e-6);
                }
                return frame;
            };
            const partial = at(0.15);
            const widths = [0, 0.25, 0.5, 0.75, 1].map(t => at(t).width);
            assert.ok(widths.every((w, i) => !i || w > widths[i - 1]));
            assert.ok(widths[1] - widths[0] > widths[2] - widths[1]);
            assert.ok(Math.abs(widths[4] - full.width) < 1e-6);
            assert.equal(at(1.5).width, full.width);
            assert.equal(at(1.5).tilt, 0);
            assert.deepEqual(at(0.15), partial);
            assert.ok(Math.hypot(at(0).x - card.x, at(0).y - card.y) < 1e-6);
            assert.equal(at(0.25).width, widths[1]);
            assert.equal(at(-0.1).width, card.width);
        }
    }
});

test('dragging a title bar shrinks continuously to card size on either monitor', () => {
    for (const origin of [0, -1280, 1280]) {
        const layout = strip({x: origin, y: 32, width: 1280, height: 768}, 4);
        const full = {x: origin + 260, y: 100, width: 760, height: 530, tilt: 0, horizon: 365};
        const card = thumbnail(layout, 0, 0, full);
        const anchor = dragAnchor(full, {...full, x: full.x - 40}, origin + 600, 124);
        const at = x => dragFrame({...full, x: origin + x - 380}, card, origin + x, 124,
            anchor, layout);
        assert.equal(at(640), null);
        assert.equal(at(280), null);
        assert.equal(at(layout.cardWidth * 1.9), null);
        assert.equal(dragFrame({...full, width: 2000}, card, origin + 280, 124,
            anchor, layout), null);
        let width = full.width;
        for (let x = 640; x >= 0; x -= 4) {
            const frame = at(x) ?? full;
            assert.ok(frame.width <= width && frame.width >= card.width - 1e-6);
            width = frame.width;
        }
        assert.ok(at(160).width < full.width && at(160).width > card.width);
        for (const key of ['width', 'height', 'tilt'])
            assert.ok(Math.abs(at(0)[key] - card[key]) < 1e-6);
    }
});

test('title drag follows the measured near edge in both directions', () => {
    const layout = strip({x: 0, y: 32, width: 1440, height: 868}, 1);
    const full = {x: 227, y: 108, width: 1080, height: 680, tilt: 0, horizon: 448};
    const card = thumbnail(layout, 0, 0, full);
    const anchor = dragAnchor(full, full, 765, 124);
    for (const [x, height] of [[286, 608], [250, 475], [225, 375], [198, 273],
        [182, 210], [160, 120], [146, 120], [169, 156], [215, 342], [292, 648]]) {
        const frame = dragFrame(full, card, x, 164, anchor, layout);
        assert.ok(Math.abs(frame.height - height) < 12);
    }
});

test('title drag stays flat through most of the shrink before turning into a card', () => {
    const layout = strip({x: 0, y: 0, width: 1440, height: 900}, 4);
    const full = {x: 261, y: 93, width: 990, height: 723, tilt: 0, horizon: 455};
    const card = thumbnail(layout, 0, 0, full);
    const anchor = dragAnchor(full, full, 837, 108);
    const at = t => dragFrame(full, card, layout.cardWidth * 1.9 * (1 - 0.484 * t), 205, anchor, layout);
    const flat = at(0.785);
    assert.equal(flat.tilt, 0);
    assert.ok(Math.abs(flat.width / flat.height - full.width / full.height) < 1e-6);
    assert.ok(Math.abs(flat.height / full.height - 235 / 694) < 0.04);
    const turning = at(0.85);
    assert.ok(turning.tilt > 0 && turning.tilt < card.tilt);
    assert.ok(turning.width / turning.height < full.width / full.height);
    assert.equal(at(1).tilt, card.tilt);
    assert.deepEqual(at(0.85), turning);
    assert.deepEqual(at(0.785), flat);
});

test('the same source pixel stays under the pointer through shrink, tilt and reversal', () => {
    const full = {x: -1040, y: 85, width: 840, height: 540, tilt: 0, horizon: 355};
    const layout = strip({x: -1280, y: 32, width: 1280, height: 768}, 4);
    const card = thumbnail(layout, 0, 0, full);
    for (const dx of [0, 24, 420, 780, 840]) {
        for (const dy of [0, 32, 270, 540]) {
            const moved = {...full, x: full.x - 30, y: full.y + 12};
            const anchor = dragAnchor(full, moved, moved.x + dx, moved.y + dy);
            assert.equal(anchor.startX, full.x + dx);
            for (const offset of [235, 175, 151, 80, 0, 50, 151, 170, 235]) {
                const x = layout.x + offset;
                const y = 260 + offset;
                const frame = dragFrame(full, card, x, y, anchor, layout);
                const [px, py] = point(projection(frame, full.width, full.height), dx, dy);
                assert.ok(Math.hypot(px - x, py - y) < 1e-6);
            }
        }
    }
});
