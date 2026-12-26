import test from 'node:test';
import assert from 'node:assert/strict';
import {destination, endpoint, gridColumns, gridDestination, menuLabel, move, pixmap, textureSize, wineMenuPosition, wineTrayItem} from '../model.js';

test('the shelf grows in compact rows and stops widening at four columns', () => {
    assert.deepEqual(Array.from({length: 11}, (_, n) => gridColumns(n)),
        [0, 1, 2, 2, 2, 3, 3, 3, 3, 3, 4]);
    for (const count of [12, 13, 16, 17, 32, 100])
        assert.equal(gridColumns(count), 4);
});

test('Dock activation matches a single Wine tray executable, including icons in the overflow', () => {
    const app = (exe, windows = 0, id = 'wine-Programs-Example.desktop') => ({
        get_id: () => id,
        get_n_windows: () => windows,
        get_app_info: () => ({get_startup_wm_class: () => exe}),
    });
    const item = (Id, props = {}) => ({props: {Id, XWine: true, Status: 'Active', ...props}});
    const drive = item('aDrive.exe');
    const other = item('Other.EXE');
    const entries = new Map([[drive, {hidden: true}], [other, {hidden: false}]]);
    assert.equal(wineTrayItem(app('adrive.exe'), entries.keys()), drive);
    assert.equal(wineTrayItem(app('other.exe'), entries.keys()), other);
    assert.equal(wineTrayItem(app('drive.exe'), entries.keys()), null);
    assert.equal(wineTrayItem(app('adrive.exe', 1), entries.keys()), null);
    assert.equal(wineTrayItem(app('adrive.exe', 0, 'native.desktop'), entries.keys()), null);
    assert.equal(wineTrayItem(app(null), entries.keys()), null);
    assert.equal(wineTrayItem(app('Wine'), [item('Wine')]), null);
    assert.equal(wineTrayItem(app('adrive.exe'), [drive, item('ADRIVE.EXE')]), null);
    for (const props of [{XWine: false}, {Status: 'Passive'}, {ItemIsMenu: true}])
        assert.equal(wineTrayItem(app('adrive.exe'), [item('adrive.exe', props)]), null);
});

test('Wine tray menus use stage coordinates and stay inside the work area', () => {
    const area = {x: 0, y: 32, width: 2304, height: 1264};
    const anchor = {app: 'adrive.exe', x: 2119, y: 32, area};
    const menu = {width: 201, height: 372};
    assert.deepEqual(wineMenuPosition(anchor, 'aDrive.exe', menu), {x: 2019, y: 32});
    assert.equal(wineMenuPosition(anchor, 'other.exe', menu), null);
    assert.equal(wineMenuPosition(anchor, 'adrive.exe', {width: 0, height: 0}), null);
    const edge = {...anchor, x: -20, y: 900, area: {x: -1280, y: 32, width: 1280, height: 992}};
    assert.deepEqual(wineMenuPosition(edge, 'adrive.exe', menu), {x: -201, y: 652});
});

test('service names and object paths resolve to distinct SNI endpoints', () => {
    assert.deepEqual(endpoint('org.example.Test', ':1.2'),
        {bus: 'org.example.Test', path: '/StatusNotifierItem'});
    assert.deepEqual(endpoint('/Tray/3', ':1.2'), {bus: ':1.2', path: '/Tray/3'});
    assert.deepEqual(endpoint('org.example.Test/Item', ':1.2'),
        {bus: 'org.example.Test', path: '/Item'});
});

test('moving a running app preserves offline and hidden apps', () => {
    const layout = [['a', false], ['offline', false], ['b', true]];
    const pinned = move(layout, 'b', false, 'a');
    assert.deepEqual(pinned, [['b', false], ['a', false], ['offline', false]]);
    assert.deepEqual(move(pinned, 'b', true), layout);
});

test('tray drops work both ways and across rows without changing pin states', () => {
    const layout = [['a', true], ['pin', false], ['b', true], ['c', true]];
    const cells = ['a', 'b', 'c'].map((id, i) => {
        const left = (i % 2) * 42;
        const top = Math.floor(i / 2) * 42;
        return {id, left, center: left + 19, right: left + 38, top, bottom: top + 38};
    });
    const drop = (id, x, y) => {
        const result = gridDestination(cells, id, x, y);
        const ordered = move(layout, id, result.hidden, result.before);
        assert.deepEqual(ordered.filter(([, hidden]) => !hidden), [['pin', false]]);
        return ordered.filter(([, hidden]) => hidden).map(([key]) => key).join('');
    };
    assert.equal(drop('a', 61, 19), 'bac');
    assert.equal(drop('b', 19, 19), 'bac');
    assert.equal(drop('c', 19, 19), 'cab');
    assert.equal(drop('a', 61, 61), 'bca');
    assert.equal(drop('a', 19, 19), 'abc');
    assert.equal(drop('a', 43, 19), 'abc');
    assert.equal(gridDestination([], 'a', 10, 10), null);
});

test('scrolling clips the drag marker but preserves the full tray order', () => {
    const cells = Array.from({length: 13}, (_, id) => {
        const left = id % 3 * 42;
        const top = Math.floor(id / 3) * 42 - 54;
        return {id, left, center: left + 19, right: left + 38, top, bottom: top + 38};
    });
    const first = gridDestination(cells, 12, 19, 4, 0, 122);
    assert.equal(first.before, 3);
    assert.deepEqual(first.marker, {x: 0, top: 0, height: 26});
    const last = gridDestination(cells, 0, 103, 92, 0, 122);
    assert.equal(last.before, 12);
    const partial = gridDestination(cells, 0, 19, 120, 0, 122);
    assert.deepEqual(partial.marker, {x: 38, top: 114, height: 8});
});

test('dragging below the panel hides the first icon without an arrow', () => {
    const pinned = [{id: 'a', center: 40}, {id: 'b', center: 60}];
    assert.deepEqual(destination(40, null, pinned, 'a', false, true), {hidden: true});
    assert.equal(destination(40, null, pinned, 'a', false).before, 'b');
    assert.equal(destination(35, null, pinned, 'b', false).before, 'a');
    assert.deepEqual(destination(90, {left: 10, right: 30}, pinned, 'b', false, true),
        {hidden: true});
});

test('arrow hides a pinned icon and can restore the last hidden one', () => {
    const arrow = {left: 10, right: 30};
    const pinned = [{id: 'a', center: 40}, {id: 'b', center: 60}];
    assert.deepEqual(destination(20, arrow, pinned, 'a', false), {hidden: true});
    assert.deepEqual(destination(20, arrow, [], 'a', true), {hidden: false, before: undefined});
    assert.equal(destination(30, arrow, pinned, 'a', false).before, 'b');
    assert.equal(destination(35, arrow, pinned, 'b', false).before, 'a');
    assert.equal(destination(70, arrow, pinned, 'a', false).before, undefined);
});

test('choose a sharp icon, validate data length, and preserve alpha', () => {
    const small = [1, 1, Uint8Array.of(128, 5, 10, 15)];
    const big = [2, 2, new Uint8Array(16)];
    assert.deepEqual(pixmap([big, small], 1).rgba, Uint8Array.of(5, 10, 15, 128));
    assert.equal(pixmap([small, big], 2).width, 2);
    assert.equal(pixmap([small, big], 3).width, 2);
    assert.equal(pixmap([[2, 2, new Uint8Array(1)]], 1), null);
});

test('fractional scaling selects the high-resolution Telegram pixmap', () => {
    const images = [16, 16, 64].map(n => [n, n, new Uint8Array(n * n * 4)]);
    assert.equal(pixmap(images, textureSize(16, 1, 1)).width, 16);
    assert.equal(textureSize(16, 1, 2), 32);
    assert.equal(pixmap(images, textureSize(16, 1, 2)).width, 64);
    assert.equal(textureSize(16, 2, 1), 32);
});

test('menu mnemonics preserve escaped underscores', () => {
    assert.equal(menuLabel('_Open A__B'), 'Open A_B');
});
