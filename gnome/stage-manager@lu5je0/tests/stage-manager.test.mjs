import test from 'node:test';
import assert from 'node:assert/strict';
import {FLIGHT_MS, Stages, strip, thumbnail, cardRadius, hoverFrame, projection, interpolate,
    flightFrame, flightProgress, dragAnchor, dragFrame, pullFrame, pullOffset} from '../model.js';
const app = w => w[0];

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
    const layout = strip({x: 0, y: 32, width: 1920, height: 1048}, 2);
    const rect = {width: 1200, height: 840};
    for (const i of [0, 1]) {
        const t = thumbnail(layout, i, 0, rect);
        const m = projection(t, rect.width, rect.height);
        const [x, top] = point(m, rect.width, 0);
        const [, bottom] = point(m, rect.width, rect.height);
        assert.equal(t.x, 16);
        assert.ok(Math.abs(x - 208) < 1);
        assert.ok(Math.abs((bottom - top) / t.height - 0.875) < 0.005);
        assert.ok(i ? bottom < t.y + t.height : top > t.y);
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
    assert.ok(Math.abs(cardRadius(hover.width, hover.height) - radius * 1.04) < 1e-6);
    assert.equal(cardRadius(64, 120), 7);
    assert.equal(cardRadius(210, 160), 11);
    assert.equal(cardRadius(10, 150), 5);
});

test('hover preserves the left midpoint and perspective without accumulating scale', () => {
    const layout = strip({x: -1280, y: 32, width: 1280, height: 768}, 3);
    const base = thumbnail(layout, 0, 0, {width: 860, height: 600});
    const hovered = hoverFrame(base);
    assert.equal(hovered.x, base.x);
    assert.equal(hovered.y + hovered.height / 2, base.y + base.height / 2);
    assert.equal(hovered.tilt, base.tilt);
    assert.equal(hovered.horizon, base.horizon);
    assert.equal(hovered.width, base.width * 1.04);
    assert.equal(hovered.height, base.height * 1.04);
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
        assert.ok(frame.width > 0 && frame.height > base.height && frame.tilt > base.tilt);
        assert.ok(Math.abs(frame.x + frame.width - base.x - base.width) < 1e-6);
    }
    const mid = flightFrame(interpolate(card, full, 0.53), full, 0.53);
    assert.ok(Math.abs(mid.x - 150) < 15);
    assert.ok(Math.abs(mid.height - 441) < 20);
    assert.ok(Math.abs(mid.height / (1 + mid.tilt) - 314) < 15);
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
                const x = startX + layout.width * 1.5 * t;
                const y = startY + t * 140;
                const frame = pullFrame(full, card, x, y, {u, v, startX, startY}, layout);
                if (t >= 1 / 3) {
                    const [px, py] = point(projection(frame, 1, 1), u, v);
                    assert.ok(Math.hypot(px - x, py - y) < 1e-6);
                }
                return frame;
            };
            const partial = at(0.15);
            const widths = [0, 0.25, 0.5, 0.75, 1].map(t => at(t).width);
            assert.ok(widths.every((w, i) => !i || w > widths[i - 1]));
            assert.ok(widths[1] - widths[0] < widths[2] - widths[1]);
            assert.ok(widths[4] - widths[3] < widths[3] - widths[2]);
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
        assert.equal(at(260), null);
        assert.equal(at(layout.width * 1.5), null);
        assert.equal(dragFrame({...full, width: 2000}, card, origin + 260, 124,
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

test('title drag stays flat through most of the shrink before turning into a card', () => {
    const layout = strip({x: 0, y: 0, width: 1440, height: 900}, 4);
    const full = {x: 261, y: 93, width: 990, height: 723, tilt: 0, horizon: 455};
    const card = thumbnail(layout, 0, 0, full);
    const anchor = dragAnchor(full, full, 837, 108);
    const at = t => dragFrame(full, card, layout.width * 1.5 * (1 - t / 2), 205, anchor, layout);
    const flat = at(0.74);
    assert.equal(flat.tilt, 0);
    assert.ok(Math.abs(flat.width / flat.height - full.width / full.height) < 1e-6);
    assert.ok(Math.abs(flat.height / full.height - 235 / 694) < 0.04);
    const turning = at(0.85);
    assert.ok(turning.tilt > 0 && turning.tilt < card.tilt);
    assert.ok(turning.width / turning.height < full.width / full.height);
    assert.equal(at(1).tilt, card.tilt);
    assert.deepEqual(at(0.85), turning);
    assert.deepEqual(at(0.74), flat);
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
            for (const offset of [210, 155, 123, 80, 0, 50, 123, 160, 210]) {
                const x = layout.x + offset;
                const y = 260 + offset;
                const frame = dragFrame(full, card, x, y, anchor, layout);
                const [px, py] = point(projection(frame, full.width, full.height), dx, dy);
                assert.ok(Math.hypot(px - x, py - y) < 1e-6);
            }
        }
    }
});
