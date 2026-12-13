import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {test} from 'node:test';
import {runInNewContext} from 'node:vm';
import * as stats from '../shared/stats.js';

const script = readFileSync(new URL('./model.js', import.meta.url), 'utf8');
const createModel = runInNewContext(script + '\ncreateModel', {...stats});
const card = (model, key) => model.cards().find(item => item.key === key);

test('状态栏双环默认深底，保留已选主题并兼容旧配置', () => {
    assert.equal(createModel().prefs.statusTheme, 'dark');
    assert.equal(createModel({interval: 2}).prefs.statusTheme, 'dark');
    assert.equal(createModel({statusTheme: 'unknown'}).prefs.statusTheme, 'dark');
    for (const statusTheme of ['white', 'dark']) {
        const model = createModel({statusTheme, visible: {disk: false}});
        assert.equal(model.prefs.statusTheme, statusTheme);
        assert.equal(model.prefs.visible.disk, false);
    }
});

test('仅浅底加深蓝绿进度弧，切换时保留弧长和高负载警示色', () => {
    const model = createModel();
    const original = stats.ringTargets(36, 54);
    assert.deepEqual(model.targets(36, 54), original);
    model.prefs.statusTheme = 'white';
    assert.deepEqual(model.targets(36, 54), [
        {...original[0], color: [0, 122, 255]},
        {...original[1], color: [0, 173, 118]},
    ]);
    assert.deepEqual(model.targets(60, 90), stats.ringTargets(60, 90));
    model.prefs.statusTheme = 'dark';
    assert.deepEqual(model.targets(36, 54), original);
});

test('双环和卡片使用相同的 CPU 与内存百分比', () => {
    const model = createModel();
    const first = {user: 1, system: 1, idle: 1};
    const memory = {used: 1024 ** 3, total: 2 * 1024 ** 3, percent: 50};
    assert.equal(model.usage({cpu: first, memory}, 1, true, false).label, 'CPU –%，内存 50%');
    const panel = model.usage({cpu: {user: 3, system: 2, idle: 8}, memory}, 2, true, true);
    assert.equal(panel.label, 'CPU 30%，内存 50%');
    assert.equal(card(model, 'cpu').value, '30%');
    assert.equal(card(model, 'memory').detail, '1.0 / 2.0 GiB');
    assert.equal(model.targets(panel.cpu, panel.memory).length, 2);
});

test('切换网卡、关闭监控项和重新开启时不产生流量尖峰', () => {
    const model = createModel({visible: {cpu: false, memory: false}});
    const network = rx => ({en0: {rx, tx: 300}});
    model.usage({network: network(100)}, 1, false, false);
    model.usage({network: network(600)}, 1.5, false, false);
    assert.match(card(model, 'network').down, /1.0 KB\/s/);
    model.toggle('network');
    assert.equal(card(model, 'network'), undefined);
    assert.ok(!Object.values(model.plan(false, false)).some(Boolean));
    assert.ok(model.plan(true, false).cpu && model.plan(true, false).memory);
    model.toggle('network');
    model.usage({network: network(20000)}, 2, false, false);
    assert.equal(card(model, 'network').down, '↓ 0 B/s');
    model.usage({network: network(21000)}, 64, false, false);
    assert.equal(card(model, 'network').chart.lines.length, 0);
});

test('磁盘按设备和真实时间差计算，收起面板丢弃基线', () => {
    const model = createModel();
    const drive = bytes => ({'Bytes (Read)': bytes, 'Bytes (Write)': 50});
    model.details({disks: {a: drive(200)}}, 10);
    model.details({disks: {a: drive(4200), b: drive(99000)}, gpu: 0}, 12);
    assert.equal(card(model, 'disk').value, '2.0 KB/s');
    assert.equal(card(model, 'gpu').value, '0%');
    model.resetDetails();
    model.details({disks: {a: drive(100000)}}, 13);
    assert.equal(card(model, 'disk').value, '– MB/s');
    assert.equal(card(model, 'gpu').value, '–%');
});

test('进程按单核计算，PID 复用后重新采样', () => {
    const model = createModel();
    const process = (start, seconds) => ({pid: 12, name: 'Editor', rss: 1024, start, seconds});
    model.details({processes: [process(1, 0)]}, 5);
    model.details({processes: [process(1, 3)]}, 7);
    assert.equal(model.processes('edit', 'cpu')[0].value, '150.0%');
    model.details({processes: [process(2, 4)]}, 9);
    assert.equal(model.processes('12', 'cpu')[0].value, '–%');
    model.resetDetails();
    assert.equal(model.processes('', 'rss').length, 0);
});

test('面板按共用顺序排列六张卡片，缺少传感器时保留单位', () => {
    const model = createModel();
    assert.deepEqual(Array.from(model.cards(), c => c.key), ['cpu', 'memory', 'network', 'disk', 'gpu', 'fan']);
    assert.equal(card(model, 'fan').value, '– RPM');
    assert.equal(card(model, 'cpu').detail, '– °C  ·  – W');
    model.usage({network: {en0: {label: 'Wi-Fi', rx: 1, tx: 3}}}, 1, true, true);
    assert.equal(card(model, 'network').value, 'Wi-Fi');
    model.toggle('fan');
    assert.equal(model.cards().length, 5);
});

test('进程计数、行数、排序和背景条宽度与 GNOME 一致', () => {
    const model = createModel();
    const processes = Array.from({length: 12}, (_, i) =>
        ({name: 'Test', pid: i + 1, start: 1, seconds: 0, rss: (i + 1) * 1024}));
    model.details({processes}, 1);
    const rows = model.processes('', 'rss');
    assert.equal(model.count(), 12);
    assert.equal(rows.length, 7);
    assert.equal(rows[0].width, 175);
    assert.equal(rows[6].width, 87);
    assert.equal(rows[6].value, '6 KiB');
    assert.equal(model.processes('', 'cpu')[0].width, 0);
});
