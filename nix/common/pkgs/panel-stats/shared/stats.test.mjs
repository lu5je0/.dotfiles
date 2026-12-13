import assert from 'node:assert/strict';
import {test} from 'node:test';
import {
    chart, chartReader, cpuUsage, formatMemory, formatRate, memorySample, preferences, ringColor, ringFrame, ringTargets,
    samplingPlan, topProcesses, updateUsage, WORKER_SECTIONS,
} from './stats.ts';

test('CPU 分项取整后之和与总使用率一致', () => {
    const usage = cpuUsage({user: 0, system: 0, idle: 0}, {user: 1, system: 1, idle: 1});
    assert.equal(usage.busy, 67);
    assert.equal(usage.user + usage.system, usage.busy);
});

test('双环保留各自的基础色，并在 60%、75%、90% 切换颜色', () => {
    for (const base of ['#63caff', '#65edbb']) {
        const percent = [0, 59, 60, 74, 75, 89, 90, 100];
        assert.deepEqual(percent.map(value => ringColor(value, base)), [
            base, base, '#ffda55', '#ffda55', '#ff983d', '#ff983d', '#ff534e', '#ff534e',
        ]);
    }
});

test('仅浅底在低负载时双环同为绿色，弧长和警示色保持一致', () => {
    const dark = ringTargets(35, 57, 'dark');
    assert.deepEqual(dark.map(ring => ring.color), [[99, 202, 255], [101, 237, 187]]);
    assert.deepEqual(ringTargets(35, 57, 'white'), [
        {...dark[0], color: [0, 173, 118]},
        {...dark[1], color: [0, 173, 118]},
    ]);
    assert.deepEqual(ringTargets(59, 60, 'white').map(ring => ring.color), [[0, 173, 118], [255, 218, 85]]);
    for (const load of [60, 75, 90])
        assert.deepEqual(ringTargets(load, load, 'white'), ringTargets(load, load, 'dark'));
});

test('外环升高、内环降低时弧长与颜色都按相同进度缓出', () => {
    const start = ringTargets(15, 95);
    const end = ringTargets(85, 35);
    assert.deepEqual(ringFrame(start, end, 0), start);
    const halfway = ringFrame(start, end, 0.5);
    for (const [i, ring] of halfway.entries()) {
        const expected = start[i].sweep * 0.25 + end[i].sweep * 0.75;
        assert.ok(Math.abs(ring.sweep - expected) < 1e-10);
    }
    assert.deepEqual(halfway[0].color, [216, 164.5, 109.5]);
    assert.deepEqual(halfway[1].color, [139.5, 198.5, 159.75]);
    assert.deepEqual(ringFrame(start, end, 1), end);
    assert.deepEqual(ringFrame(start, end, 1.2), end);
});

test('单环跨阈值过渡不影响另一环，中途反向从已显示的帧开始', () => {
    const start = ringTargets(59, 42);
    const end = ringTargets(60, 42);
    const mid = ringFrame(start, end, 0.25);
    assert.notDeepEqual(mid[0].color, start[0].color);
    assert.notDeepEqual(mid[0].color, end[0].color);
    assert.deepEqual(mid[1], start[1]);
    assert.deepEqual(ringFrame(mid, start, 0), mid);
    assert.deepEqual(ringFrame(mid, start, 1), start);
});

test('空载和满载之间连续变化，延迟帧也不会越界', () => {
    const empty = ringTargets(undefined, 0);
    const full = ringTargets(100, 100);
    const mid = ringFrame(empty, full, 0.5);
    for (const i of [0, 1]) {
        assert.equal(empty[i].sweep, 0);
        assert.equal(mid[i].sweep, Math.PI * 1.5);
        assert.equal(full[i].sweep, Math.PI * 2);
        assert.equal(ringFrame(full, empty, 1.05)[i].sweep, 0);
    }
});

test('上传下载按字节每秒显示', () => {
    assert.equal(formatRate(0), '0 B/s');
    assert.equal(formatRate(320000), '320 KB/s');
    assert.equal(formatRate(8400000), '8.4 MB/s');
});

test('进程按 CPU 或 RSS 降序，先搜索全部进程再取前几项', () => {
    const rows = [
        {name: 'gnome-shell', title: 'GNOME Shell', pid: 258, cpu: 5.5, rss: 4096},
        {name: 'chrome', title: 'Google Chrome', pid: 466, cpu: 101.2, rss: 2048},
        {name: 'kitty', pid: 790, cpu: null, rss: 8192},
    ];
    const ids = (query, sort, n = 2) => topProcesses(rows, query, sort, n).map(row => row.pid);
    assert.deepEqual(ids('', 'cpu'), [466, 258]);
    assert.deepEqual(ids('', 'rss'), [790, 258]);
    assert.deepEqual(ids('79', 'cpu', 1), [790]);
    assert.deepEqual(ids('  GNOme sH ', 'rss'), [258]);
    assert.deepEqual(ids('Gnome-sh', 'rss'), [258]);
    assert.deepEqual(ids('missing', 'cpu'), []);
    assert.equal(rows[0].pid, 258);
});

test('设置省略的项目默认开启，显式关闭和采样间隔可保存', () => {
    const defaults = preferences();
    assert.equal(defaults.interval, 1);
    assert.equal(defaults.statusTheme, 'dark');
    assert.equal(preferences({interval: 2}).statusTheme, 'dark');
    assert.equal(preferences({statusTheme: 'unknown'}).statusTheme, 'dark');
    assert.ok(Object.values(defaults.visible).every(Boolean));
    const saved = preferences({visible: {fan: false, processes: false}, interval: 5, statusTheme: 'white'});
    assert.equal(saved.statusTheme, 'white');
    assert.deepEqual(WORKER_SECTIONS.filter(key => saved.visible[key]), ['disk', 'gpu']);
    assert.deepEqual(preferences(JSON.parse(JSON.stringify(saved))), saved);
    assert.equal(preferences({interval: 0}).interval, 1);
});

test('全部关闭后只在顶栏刷新时读 CPU 和内存，不读网卡', () => {
    const {visible} = preferences();
    for (const key of Object.keys(visible))
        visible[key] = false;
    assert.deepEqual(samplingPlan(visible, false, true),
        {cpu: false, memory: false, network: false});
    assert.deepEqual(samplingPlan(visible, true, true),
        {cpu: true, memory: true, network: false});
    assert.deepEqual(WORKER_SECTIONS.filter(key => visible[key]), []);
});

test('采样间隔内保留内存读数，历史按真实时间淘汰，失败后重建基线', () => {
    const history = {cpu: [], network: []};
    const {visible} = preferences();
    let previous;
    const tick = (time, counters, memory) => {
        const plan = samplingPlan(visible, !!memory, false);
        previous = updateUsage(previous, history, visible, plan, {time, counters, memory});
    };
    const counters = n => ({user: n, system: 0, idle: n});
    tick(1, counters(1), memorySample(2 ** 30, 2 ** 31));
    tick(1.5, counters(2));
    assert.equal(previous.cpu.busy, 50);
    assert.equal(previous.memory.percent, 50);
    assert.equal(formatMemory(previous.memory), '1.0 / 2.0 GiB');
    tick(2, null);
    tick(3, counters(3));
    assert.equal(previous.cpu, null);
    tick(64, counters(4));
    assert.deepEqual(history.cpu.map(point => point.time), [64]);
});

test('CPU 分项共用纵轴，上传下载独立缩放，磁盘按最近一分钟靠右绘制', () => {
    const cpu = chart('cpu', [{busy: 50, system: 25}, {busy: 100, system: 5}]);
    assert.deepEqual(cpu.lines[1].points[0], [0, 0.75]);
    const network = chart('network', [{up: 0, down: 1024}, {up: 2048, down: 0}]);
    assert.deepEqual(network.lines[0].points, [[0, 0.5], [1, 0]]);
    assert.deepEqual(network.lines[1].points, [[0, 1], [1, 0.5]]);
    const disk = chart('disk', [{time: 2, read: 0, write: 0}, {time: 5, read: 10, write: 0}]);
    assert.equal(disk.lines[0].points[0][0], 0.95);
});

test('折线按采样时间滑动，旧点退出，新点从右端延伸，同一批数据只过渡一次', () => {
    const read = chartReader();
    const data = [1, 2, 3, 4].map(time => ({time, rpm: time * 350}));
    const a = read('fan', data.slice(0, 2));
    const b = read('fan', data.slice(0, 3));
    assert.deepEqual(b.lines[0].from, [...a.lines[0].points, [1, 0.5]]);
    const c = read('fan', data.slice(1));
    assert.deepEqual(c.lines[0].from, [[0, 0.75], [0.5, 0.5], [1, 0.25], [1, 0.25]]);
    assert.deepEqual(c.lines[0].points, [[0, 0.5], [0, 0.5], [0.5, 0.25], [1, 0]]);
    assert.equal(c, read('fan', data.slice(1)));
    assert.deepEqual(read('fan', []).lines, []);
    assert.equal(read('fan', data).lines[0].from, undefined);
});
