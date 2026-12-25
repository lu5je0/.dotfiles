import assert from 'node:assert/strict';
import test from 'node:test';
import {badgeMetrics, dividerMetrics, favoriteDrop, geometry, iconCoverage, itemsFor, overlaps, PERIOD, rise, tileMetrics, wave} from '../model.js';

const app = id => ({get_id: () => id});
const row = n => Array.from({length: n}, (_, i) => ({separator: i === n - 2 && n > 3}));
const screen = {x: 0, y: 0, width: 1440, height: 900};

test('both dividers cover the same whole pixels at fractional monitor scales', () => {
    for (const scale of [1, 1.25, 1.5, 5 / 3, 1.75, 2]) {
        for (const origin of [0, 735, 736, 737]) {
            for (const position of [653, 708]) {
                const {offset, thickness} = dividerMetrics(origin, position, scale);
                const left = (origin + position + offset) * scale;
                assert.ok(Math.abs(left - Math.round(left)) < 1e-6);
                assert.equal(thickness * scale, Math.round(scale));
                assert.ok(Math.abs((offset + (thickness - 1) / 2) * scale) <= 0.500001);
            }
        }
    }
});

test('the glass follows both group boundaries even if only the favourite order changes', () => {
    const monitor = {...screen, geometry_scale: 5 / 3};
    const layout = n => geometry(monitor, 32, Array.from({length: 18},
        (_, i) => ({separator: i === n || i === 15})), 36, 'bottom');
    const a = layout(11);
    const b = layout(12);
    assert.equal(a.width, b.width);
    assert.equal(a.dividers.length, 2);
    assert.notEqual(a.dividers[0].center, b.dividers[0].center);
    assert.deepEqual(a.dividers[1], b.dividers[1]);
    for (const {center, thickness} of a.dividers) {
        const x = (a.x + center - thickness / 2) * monitor.geometry_scale;
        assert.ok(Math.abs(x - Math.round(x)) < 1e-6);
        assert.equal(thickness * monitor.geometry_scale, 2);
    }
    assert.deepEqual(geometry(screen, 32, row(3), 36, 'left').dividers, []);
});

test('dropping preserves hidden favorites and never duplicates an app', () => {
    const ids = ['a', 'missing', 'b', 'c'];
    const visible = ['a', 'b', 'c'];
    assert.deepEqual(favoriteDrop(ids, visible, 'c', 0), ['c', 'a', 'missing', 'b']);
    assert.deepEqual(favoriteDrop(ids, visible, 'a', 3), ['missing', 'b', 'c', 'a']);
    assert.deepEqual(favoriteDrop(ids, visible, 'x', 1), ['a', 'missing', 'x', 'b', 'c']);
    assert.deepEqual(favoriteDrop(ids, visible, 'a', 0), ids);
});

test('a touching window on the adjacent screen does not hide the Dock', () => {
    const win = {x: -320, y: 100, width: 320, height: 510};
    assert.equal(overlaps(screen, win), false);
    assert.equal(overlaps(screen, {...win, x: -319}), true);
    assert.equal(overlaps(screen, {...win, x: 150, y: 900}), false);
});

test('launch parabola matches the measured 40 pt Dock and has no accumulated offset', () => {
    assert.equal(PERIOD, 700);
    for (const [ms, distance] of [[0, 0], [51, 3], [129, 8], [198, 10],
        [264, 12], [350, 13], [490, 11], [589, 7], [650, 3], [700, 0]]) {
        assert.ok(Math.abs(rise(ms / PERIOD, 40) - distance) < 1);
        assert.ok(Math.abs(rise(1 - ms / PERIOD, 40) - rise(ms / PERIOD, 40)) < 1e-8);
    }
    assert.equal(rise(-0.5, 40), 0);
    assert.equal(rise(1.04, 40), 0);
    assert.equal(rise(0.5, 80), 26);
});

test('favorite order survives running state changes and duplicate app objects', () => {
    const list = itemsFor([app('c'), app('a')], [app('b'), app('a'), app('d'), app('b')], true);
    assert.deepEqual(list.map(i => i.id), ['c', 'a', 'b', 'd', '#downloads', '#trash', '#applications']);
    assert.deepEqual(list.filter(i => i.separator).map(i => i.id), ['b', '#downloads']);
    assert.deepEqual(itemsFor([], [], false), [{id: '#applications', separator: false}]);
    assert.deepEqual(itemsFor([app('a')], [], false).at(-1), {id: '#applications', separator: true});
    assert.equal(itemsFor([], [app('b')], false)[0].separator, false);
});

test('glass, edge gap and pitch match the right side of a 1440 by 900 desktop', () => {
    const g = geometry(screen, 30, row(17), 40, 'right');
    assert.equal(g.depth, 54);
    assert.equal(g.margin, 5);
    assert.equal(g.reserve, 60);
    assert.equal(g.pitch, 42);
    assert.equal(g.x, 1381);
    assert.ok(Math.abs(g.y + g.height / 2 - 465) <= 0.5);
    assert.equal(g.slots[0].center, 24);
    assert.equal(g.height - g.slots.at(-1).center, 24);
    assert.equal(g.slots[15].center - g.slots[14].center, 61);
    assert.equal(g.sign, -1);
});

test('maximized windows stop one point before the visible glass at every size', () => {
    for (const side of ['bottom', 'left', 'right']) {
        for (let size = 28; size <= 80; size++) {
            for (const count of [5, 21, 46]) {
                const g = geometry(screen, 30, row(count), size, side);
                const innerEdge = side === 'bottom' ? screen.height - g.y :
                    side === 'right' ? screen.width - g.x : g.x + g.width;
                assert.equal(g.reserve - innerEdge, 1);
            }
        }
    }
});

test('visible 32 pt icons leave 3 pt before a 4 pt dot, even with transparent borders', () => {
    const pixels = new Uint8Array(10 * 44);
    for (let y = 1; y < 9; y++)
        for (let x = 1; x < 9; x++)
            pixels[y * 44 + x * 4 + 3] = 255;
    pixels[3] = 64;
    const coverage = iconCoverage(pixels, 10, 10, 44, 4);
    assert.equal(coverage, 0.8);
    for (const position of ['left', 'right', 'bottom']) {
        const g = geometry(screen, 30, row(10), 40, position);
        for (const fraction of [1, coverage]) {
            const {icon, cross, dot, outer} = tileMetrics(g, fraction);
            assert.equal(icon * fraction, 32);
            assert.equal(dot, 4);
            assert.equal((cross + icon / 2 - outer - dot / 2) * g.sign, 21);
            assert.equal(Math.min(outer, g.depth - outer - dot), 4);
        }
    }
});

test('logical offsets, crowded lists and panel avoidance on each edge', () => {
    for (const position of ['right', 'bottom', 'left']) {
        for (const width of [800, 1280, 1920, 3440]) {
            const monitor = {x: -width, y: 147, width, height: Math.round(width * 0.625)};
            for (const n of [1, 4, 15, 26, 45]) {
                const g = geometry(monitor, 32, row(n), 52, position);
                assert.ok(g.x >= monitor.x && g.x + g.width <= 0);
                assert.ok(g.y >= 179 && g.y + g.height <= monitor.y + monitor.height);
                assert.equal(g.slots.length, n);
                assert.ok(g.slots[0].center >= g.size / 2);
                assert.ok(g.slots.at(-1).center <= g.extent - g.size / 2);
                assert.equal(g.sign, position === 'left' ? 1 : -1);
                assert.ok(g.size <= 52);
            }
        }
    }
});

test('magnification expands neighbours symmetrically and respects available space', () => {
    const {slots, pitch} = geometry(screen, 30, row(11), 40, 'bottom');
    const frames = wave(slots, pitch, slots[4].center, 1, 300);
    assert.equal(frames[4].scale, 1.62);
    assert.ok(frames[3].scale > frames[2].scale && frames[2].scale > 1);
    assert.equal(frames[3].scale, frames[5].scale);
    assert.ok(frames[3].offset < 0 && frames[5].offset > 0);
    for (const space of [0, 2, 20, 64]) {
        const limited = wave(slots, pitch, slots[0].center, 1, space);
        for (const {offset, scale} of limited) {
            assert.ok(Math.abs(offset) <= space + 1e-6);
            assert.ok(scale >= 1 && scale <= 1.62);
        }
    }
    assert.ok(wave(slots, pitch, 0, 0, 100).every(f => f.scale === 1 && f.offset === 0));
});

test('running dots change diameter at 33 pt and stay against the outer edge', () => {
    for (const size of [28, 32, 33, 40, 46, 80]) {
        for (const side of ['left', 'right', 'bottom']) {
            const frame = geometry(screen, 30, row(4), size, side);
            const {outer, dot} = tileMetrics(frame);
            assert.equal(dot, size < 33 ? 3 : 4);
            const centre = outer + dot / 2;
            const inset = side === 'left' ? centre : frame.depth - centre;
            assert.ok(Math.abs(inset - 6) <= 0.5);
        }
    }
});

test('red number badges grow inwards without moving their right edge', () => {
    assert.deepEqual(badgeMetrics(40, 1),
        {text: '1', height: 16, width: 16, offset: 12.5, font: 11});
    assert.equal(badgeMetrics(40, 99).width, 21);
    assert.equal(badgeMetrics(40, 100).text, '99+');
    assert.equal(badgeMetrics(80, 2).height, 32);
});
