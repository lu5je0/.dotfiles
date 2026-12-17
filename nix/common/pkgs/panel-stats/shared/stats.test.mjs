import {Details, ranges} from './details.ts';
import assert from 'node:assert/strict';
import {test} from 'node:test';
import {
    chart, chartReader, COLORS, coreBars, cpuUsage, formatMemory, formatRate, memorySample, preferences, ringFrame, ringTargets,
    processRowCount, samplingPlan, topProcesses, updateUsage, WORKER_SECTIONS,
} from './stats.ts';

test('按剩余高度放下完整进程行，保留一行下限和各页行数上限', () => {
    assert.equal(processRowCount(0, 8), 1);
    assert.equal(processRowCount(202, 8), 6);
    assert.equal(processRowCount(235, 8), 7);
    assert.equal(processRowCount(246, 8), 7);
    assert.equal(processRowCount(247, 8), 8);
    assert.equal(processRowCount(500, 7), 7);
});

test('24 个逻辑 CPU 按物理核心和核类型分组，柱宽相同且铺满图表', () => {
    const bars = coreBars(Array.from({length: 16}, (_, i) => i < 8 ? [i, i + 20] : [i]), 8);
    assert.equal(bars.length, 24);
    assert.deepEqual(bars.slice(14, 17).map(b => [b.core, b.efficiency, b.busy]),
        [[7, false, 7], [7, false, 27], [8, true, 8]]);
    assert.ok(bars.every(b => b.width === bars[0].width));
    const gap = i => bars[i].x - bars[i - 1].x - bars[i].width;
    assert.ok(gap(1) > 0 && gap(1) < gap(2) && gap(2) < gap(16));
    assert.equal(bars[0].x, 0);
    assert.equal(bars.at(-1).x + bars.at(-1).width, 1);
});

test('CPU 分项取整后之和与总使用率一致', () => {
    const usage = cpuUsage({user: 0, system: 0, idle: 0}, {user: 1, system: 1, idle: 1});
    assert.equal(usage.busy, 67);
    assert.equal(usage.user + usage.system, usage.busy);
});

test('双环按各自负载从绿渐变到黄、橙、红，90% 起保持红色', () => {
    const loads = [0, 30, 45, 60, 75, 90, 100];
    const colors = [
        [60, 222, 134], [98, 227, 104], [177, 223, 95], [255, 218, 85],
        [255, 152, 61], [255, 83, 78], [255, 83, 78],
    ];
    const rings = loads.map((load, i) => ringTargets(load, loads.at(-1 - i)));
    assert.deepEqual(rings.map(pair => pair[0].color), colors);
    assert.deepEqual(rings.map(pair => pair[1].color), colors.toReversed());
});

test('浅底使用更深的绿色，弧长和警示色保持一致', () => {
    const dark = ringTargets(0, 30);
    assert.deepEqual(ringTargets(0, 30, 'white'), [
        {...dark[0], color: [0, 157, 105]},
        {...dark[1], color: [37, 185, 83]},
    ]);
    for (const load of [60, 70, 75, 90, 100])
        assert.deepEqual(ringTargets(load, load, 'white'), ringTargets(load, load, 'dark'));
});

test('两种主题的双环在颜色节点前后都平滑过渡', () => {
    for (const theme of ['dark', 'white']) {
        for (let load = 1; load <= 90; load++) {
            const before = ringTargets(load - 1, load - 1, theme)[0].color;
            const after = ringTargets(load, load, theme)[0].color;
            assert.notDeepEqual(before, after);
            assert.ok(after.every((c, i) => Math.abs(c - before[i]) <= 8));
        }
    }
});

test('外环升高、内环降低时弧长与颜色都按相同进度缓出', () => {
    const start = ringTargets(15, 95);
    const end = ringTargets(85, 35);
    assert.deepEqual(ringFrame(start, end, 0), start);
    const halfway = ringFrame(start, end, 0.5);
    for (const [i, ring] of halfway.entries()) {
        const expected = start[i].sweep * 0.25 + end[i].sweep * 0.75;
        assert.ok(Math.abs(ring.sweep - expected) < 1e-10);
        assert.deepEqual(ring.color, start[i].color.map((v, j) => v * 0.25 + end[i].color[j] * 0.75));
    }
    assert.deepEqual(ringFrame(start, end, 1), end);
    assert.deepEqual(ringFrame(start, end, 1.2), end);
});

test('单环经过颜色节点不影响另一环，中途反向从已显示的帧开始', () => {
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

test('设置省略的项目默认开启，保留显示选项，忽略旧采样间隔', () => {
    const defaults = preferences();
    assert.equal(defaults.statusTheme, 'dark');
    assert.equal(preferences({interval: 2}).statusTheme, 'dark');
    assert.equal(preferences({statusTheme: 'unknown'}).statusTheme, 'dark');
    assert.ok(Object.values(defaults.visible).every(Boolean));
    const saved = preferences({visible: {fan: false, processes: false}, interval: 5, statusTheme: 'white'});
    assert.equal(saved.statusTheme, 'white');
    assert.deepEqual(WORKER_SECTIONS.filter(key => saved.visible[key]), ['disk', 'gpu']);
    assert.deepEqual(preferences(JSON.parse(JSON.stringify(saved))), saved);
    assert.ok(!('interval' in saved));
});

test('全部关闭后只在顶栏刷新时读 CPU 和内存，不读网卡', () => {
    const {visible} = preferences();
    for (const key of Object.keys(visible))
        visible[key] = false;
    for (const open of [true, false])
        assert.deepEqual(samplingPlan(visible, 0, open), {disk: false, gpu: false, network: false});
    assert.deepEqual(WORKER_SECTIONS.filter(key => visible[key]), []);
});

test('双环每秒读取内存，历史按真实时间淘汰，失败后重建基线', () => {
    const history = {cpu: [], network: []};
    const {visible} = preferences();
    let previous;
    visible.memory = false;
    const tick = (time, counters) => {
        const memory = memorySample(2 ** 30, 2 ** 31);
        const plan = samplingPlan(visible, time, false);
        previous = updateUsage(previous, history, visible, plan, {time, counters, memory});
    };
    const counters = n => ({user: n, system: 0, idle: n});
    tick(0, counters(1));
    tick(1, counters(2));
    assert.equal(previous.cpu.busy, 50);
    assert.equal(previous.memory.percent, 50);
    assert.equal(formatMemory(previous.memory), '1.0 / 2.0 GiB');
    tick(2, null);
    tick(3, counters(3));
    assert.equal(previous.cpu, null);
    tick(64, counters(4));
    assert.deepEqual(history.cpu.map(point => point.time), [64]);
});

test('总览的 CPU 分项和上下行分别共用纵轴，磁盘按最近一分钟靠右绘制', () => {
    const cpu = chart('cpu', [{busy: 50, system: 25}, {busy: 100, system: 5}]);
    assert.deepEqual(cpu.lines[1].points[0], [0, 0.75]);
    const network = chart('network', [{up: 0, down: 1000}, {up: 2000, down: 0}]);
    assert.equal(network.base, 1);
    assert.deepEqual(network.lines.map(line => line.color), [COLORS.down, COLORS.network]);
    assert.deepEqual(network.lines[0].points, [[0, 0.5], [1, 1]]);
    assert.deepEqual(network.lines[1].points, [[0, 1], [1, 0]]);
    const disk = chart('disk', [{time: 2, read: 0, write: 0}, {time: 5, read: 10, write: 0}]);
    assert.equal(disk.lines[0].points[0][0], 0.95);
});

test('磁盘总览从五秒切到一秒采样时，读写曲线连续滑过一分钟左边界', () => {
    const model = new Details();
    const read = chartReader();
    const tick = time => {
        const write = Math.max(0, time - 5) * 400;
        const read = Math.min(time, 5) * 400;
        model.recordTotals(time, {disk: {write, read}}, null);
    };
    for (let time = 0; time <= 65; time += 5)
        tick(time);
    let previous = read('disk', model.diskHistory);
    for (const time of [66, 67.5, 68, 69, 70, 71]) {
        tick(time);
        const next = read('disk', model.diskHistory);
        const t = Math.min(1, (time - 65) / 5);
        for (const [i, line] of next.lines.entries()) {
            assert.equal(line.points[0][0], 0);
            assert.ok(Math.abs(line.points[0][1] - (i ? t : 1 - t)) < 1e-9);
            assert.deepEqual(line.from[0], previous.lines[i].points[0]);
            assert.equal(line.points.length, line.from.length);
            assert.equal(line.points.at(-1)[0], 1);
        }
        previous = next;
    }
    tick(140);
    assert.deepEqual(read('disk', model.diskHistory).lines, []);
    tick(141);
    assert.equal(read('disk', model.diskHistory).lines[0].points[0][0], 1 - 1 / 60);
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

test('收起时总量每五秒采集，展开后每秒采集，速率和图表使用实际时间差', () => {
    const {visible} = preferences();
    const history = {cpu: [], network: []};
    const model = new Details();
    let previous;
    for (let time = 0; time <= 12; ++time) {
        const open = time === 6 || time === 7;
        const plan = samplingPlan(visible, time <= 7 ? time : time - 7, open);
        const due = [0, 5, 6, 7, 12].includes(time);
        assert.deepEqual(plan, {network: due, disk: due, gpu: due});
        previous = updateUsage(previous, history, visible, plan, {
            time, counters: {user: time, idle: time, system: 0}, memory: memorySample(time + 1, 100),
            network: plan.network ? new Map([['en0', {rx: time * 10, tx: time * 5}]]) : null,
        });
        model.recordUsage(previous, visible);
        if (time === 7)
            model.reset();
        if (time >= 5)
            assert.deepEqual(previous.rates, {down: 10, up: 5});
    }
    assert.equal(history.cpu.length, 12);
    assert.deepEqual(history.network.map(s => s.time), [0, 5, 6, 7, 12]);
    assert.equal(chart('network', history.network).lines[0].points[1][0], 5 / 12);
    model.select('network');
    assert.equal(model.view().chart.lines[0].points.length, 5);
    model.select('memory');
    assert.equal(model.view().chart.lines[0].points.length, 13);
});

test('详情百分比固定五档，风扇按窗口最高转速向上取整，刻度与曲线共用量程', () => {
    const model = new Details();
    for (const key of ['cpu', 'memory', 'gpu']) {
        model.select(key);
        assert.deepEqual(model.view().chart.ticks.map(t => t.text), ['100%', '75%', '50%', '25%', '0%']);
    }
    model.select('fan');
    model.devices(1, {rpm: 2200}, []);
    model.devices(2, {rpm: 1800}, []);
    const {chart, info} = model.view();
    assert.deepEqual(chart.ticks.map(t => t.text), ['2400', '1800', '1200', '600', '0']);
    assert.deepEqual(chart.lines[0].points.at(-1), [1, 0.25]);
    assert.deepEqual(info.at(-1), ['最高', '2200 RPM']);
});

test('网络详情在各时间窗口左端按原始采样时间裁剪上下行，合并峰值后仍贴边', () => {
    for (const seconds of ranges) {
        const model = new Details();
        model.select('network');
        const sample = time => {
            const down = time === 0 ? 400 : 0;
            model.recordUsage({time, networkTime: time, rates: {down, up: 400 - down}}, {network: true});
        };
        for (let time = 0; time < seconds; time += 5)
            sample(time);
        for (const offset of [0, 1, 2.5, 5, 6]) {
            sample(seconds + offset);
            const t = Math.min(1, offset / 5);
            const {lines} = model.view(seconds).chart;
            assert.equal(lines.length, 2);
            for (const [i, {points}] of lines.entries()) {
                assert.equal(points[0][0], 0);
                assert.ok(Math.abs(points[0][1] - (i ? 1 - t : t)) < 1e-9);
                assert.ok(points[1][0] > 0);
                assert.equal(points.at(-1)[0], 1);
            }
        }
    }
});

test('网络详情刚开始采样或中断超过整个窗口时不向左补线', () => {
    const model = new Details();
    model.select('network');
    for (const time of [0, 1, 80, 81]) {
        model.recordUsage({time, networkTime: time, rates: {down: 2, up: 1}}, {network: true});
        const {lines} = model.view().chart;
        if (time === 0 || time === 80)
            assert.deepEqual(lines, []);
        else
            assert.deepEqual(lines.map(line => line.points[0][0]), [59 / 60, 59 / 60]);
    }
});

test('下载和上传共用五档刻度，任一方向可抬高上限，峰值移出后延迟缩小，切换窗口立即重算', () => {
    const model = new Details();
    model.select('network');
    const sample = (time, up, down) =>
        model.recordUsage({time, networkTime: time, rates: {up, down}}, {network: true});
    const ticks = (seconds = 60) => model.view(seconds).chart.ticks.map(t => t.text);
    sample(0, 4.15e6, 20.5e6);
    sample(60, 6e6, 12e6);
    const {chart, tint, other, primary, secondary} = model.view();
    assert.equal(chart.base, 1);
    assert.deepEqual([primary, secondary], ['↓ 12.0 MB/s', '↑ 6.0 MB/s']);
    assert.deepEqual([tint, other], [COLORS.down, COLORS.network]);
    assert.deepEqual(chart.lines.map(line => line.color), [tint, other]);
    assert.deepEqual(ticks(), ['24 MB/s', '18 MB/s', '12 MB/s', '6 MB/s', '0 MB/s']);
    assert.ok(chart.ticks.every(tick => tick.color === COLORS.muted));
    assert.deepEqual(chart.lines.map(line => line.points.at(-1)), [[1, 0.5], [1, 0.75]]);
    sample(61, 1, 0);
    assert.equal(ticks()[0], '24 MB/s');
    sample(65, 1, 0);
    assert.equal(ticks()[0], '12 MB/s');
    assert.deepEqual(model.view().chart.lines[0].points[0], [0, 0]);
    assert.equal(ticks(300)[0], '24 MB/s');
    assert.equal(ticks(60)[0], '12 MB/s');
    sample(66, 30e6, 0);
    assert.equal(ticks()[0], '32 MB/s');
    assert.deepEqual(model.view().chart.lines.map(line => line.points.at(-1)), [[1, 1], [1, 0.0625]]);
});

test('磁盘读写从底部零点共用量程，总览和详情都按较高速率绘制', () => {
    const model = new Details();
    model.select('disk');
    const tick = (time, write, read) => model.recordTotals(time, {disk: {write, read}}, null);
    tick(0, 0, 0);
    tick(1, 0, 0);
    tick(2, 0, 800);
    const {chart: idle} = model.view();
    assert.equal(idle.base, 1);
    assert.deepEqual(idle.ticks.map(t => t.text), ['800 B/s', '600 B/s', '400 B/s', '200 B/s', '0 B/s']);
    assert.deepEqual(idle.lines.map(line => line.points.at(-1)), [[1, 1], [1, 0]]);
    tick(3, 40e6, 80e6 + 800);
    const {chart: detail, tint, other} = model.view();
    assert.deepEqual(detail.ticks.map(t => t.text), ['80 MB/s', '60 MB/s', '40 MB/s', '20 MB/s', '0 MB/s']);
    for (const graph of [detail, chart('disk', model.diskHistory)]) {
        assert.deepEqual(graph.lines.map(line => line.color), [tint, other]);
        assert.deepEqual(graph.lines.map(line => line.points.at(-1)), [[1, 0.5], [1, 0]]);
    }
    tick(4, 160e6, 110e6 + 800);
    const {chart: writes} = model.view();
    assert.equal(writes.ticks[0].text, '120 MB/s');
    assert.deepEqual(writes.lines.map(line => line.points.at(-1)), [[1, 0], [1, 0.75]]);
});

test('磁盘按进程和启动时间差分，排序、搜索、行数限制、重进和计数器重置', () => {
    const model = new Details();
    model.select('disk');
    const row = (pid, write, start = 1) => ({pid, name: 'app ' + pid, start, write, read: 200 - pid, cpu: 0, rss: 1});
    model.devices(10, {}, Array.from({length: 9}, (_, i) => row(i + 1, 10)));
    assert.equal(model.view().rows[0][2], '–');
    const rows = Array.from({length: 7}, (_, i) => ({...row(i + 1, 10 + 2 * i), read: 213 - 3 * i}));
    model.devices(12, {}, [...rows, row(8, 0), row(9, 200, 2)]);
    assert.equal(model.view(60, '', 0, 8).rows.length, 8);
    assert.equal(model.view().rows[0][2], '6 B/s');
    assert.deepEqual(model.view().columns, ['写入 ↓', '读取']);
    for (const column of [1, 1, 0, 0]) {
        const view = model.view(60, '', column, 2);
        assert.deepEqual(view.columns, column ? ['写入', '读取 ↓'] : ['写入 ↓', '读取']);
        assert.deepEqual(view.rows.map(r => r[1]), column ? ['1', '2'] : ['7', '6']);
    }
    assert.deepEqual(model.view(60, '', 0, 9).rows.slice(-3).map(r => r[2]), ['0 B/s', '–', '–']);
    assert.equal(model.view(60, 'APP 9', 0, 1).rows[0][0], 'app 9');
    model.select();
    model.select('disk');
    model.devices(14, {}, [row(1, 110)]);
    assert.equal(model.view().rows[0][2], '–');
});

test('网络上下行排序互相独立，切页后清空流量行，连接页区分无线和有线协商速率', () => {
    const model = new Details();
    model.select('network');
    assert.equal(model.connection, true);
    assert.equal(model.view().table, false);
    model.select('network', false);
    model.traffic([{name: 'A', pid: 1, up: 20, down: 2}, {name: 'B', pid: 2, up: 10, down: 3}]);
    assert.deepEqual(model.view().columns, ['下载 ↓', '上传']);
    assert.deepEqual(model.view(60, '', 0, 1).rows, [['B', '2', '3 B/s', '10 B/s']]);
    assert.equal(model.view(60, 'A', 0, 1).rows[0][0], 'A');
    for (const column of [1, 1, 0, 0]) {
        const view = model.view(60, '', column);
        assert.deepEqual(view.columns, column ? ['下载', '上传 ↓'] : ['下载 ↓', '上传']);
        assert.deepEqual(view.rows.map(r => r[0]), column ? ['A', 'B'] : ['B', 'A']);
    }
    model.select('network', true);
    model.devices(1, {links: [{name: 'en0', wifi: true, speed: 1201}, {name: 'en1', wifi: false, speed: 2500}]}, []);
    const {info, infoDividers} = model.view();
    assert.deepEqual(info.slice(0, 3), [['Wi-Fi', 'en0'], ['网络名称', '–'], ['协商速率', '1201 Mbps']]);
    assert.deepEqual(info.slice(infoDividers[0], infoDividers[0] + 2), [['以太网', 'en1'], ['协商速率', '2.5 Gbps']]);
    model.select('network', false);
    assert.deepEqual(model.view().rows, []);
});

test('有协商速率的网口优先，同组保持采样顺序，速率变化时重新分组', () => {
    const model = new Details();
    model.select('network');
    const links = [
        {name: 'en3', wifi: false}, {name: 'en4', wifi: false, speed: 0},
        {name: 'en0', wifi: true, speed: 866}, {name: 'en1', wifi: false, speed: 2500},
        {name: 'en2', wifi: false, speed: -1},
    ];
    function order() {
        const {info, infoDividers} = model.view();
        return [0, ...infoDividers].map(i => info[i][1]);
    }
    model.devices(1, {links}, []);
    assert.deepEqual(order(), ['en0', 'en1', 'en3', 'en4', 'en2']);
    model.devices(2, {links: links.map(link => ({...link, speed: link.name === 'en4' ? 100 : 0}))}, []);
    assert.deepEqual(order(), ['en4', 'en3', 'en0', 'en1', 'en2']);
});

test('连接信息只在相邻网口之间分隔，网口增减和无线信号行会更新分隔位置', () => {
    const model = new Details();
    model.select('network');
    const a = {name: 'en3', wifi: false}, b = {name: 'en4', wifi: false}, wifi = {name: 'en0', wifi: true};
    for (const links of [[a, b], [wifi, a, b], [b], []]) {
        model.devices(1, {links}, []);
        const {info, infoDividers} = model.view();
        assert.deepEqual(infoDividers.map(i => info[i][1]), links.slice(1).map(link => link.name));
        for (const i of infoDividers)
            assert.equal(info[i - 1][0], '网卡累计');
    }
});

test('内存曲线跨面板会话保留，只记实际采样点并淘汰一小时前的历史', () => {
    const model = new Details();
    model.select('memory');
    const {visible} = preferences();
    const tick = time => model.recordUsage({time, memory: memorySample(3, 4)}, visible);
    for (const time of [1, 61, 121])
        tick(time);
    assert.equal(model.view(60).chart.lines[0].points.length, 2);
    assert.equal(model.view(300).chart.lines[0].points.length, 3);
    model.reset();
    tick(122);
    model.select('memory');
    assert.equal(model.view(300).chart.lines[0].points.length, 4);
    tick(3723);
    assert.equal(model.view(3600).chart.lines.length, 0);
});

test('详情复用进程列表，固定按对应指标降序显示八行，不继承总览的筛选与排序', () => {
    const model = new Details();
    const rows = Array.from({length: 11}, (_, i) =>
        ({pid: i + 1, name: 'Editor', start: 1, cpu: 10 - i, rss: i * 1024}));
    model.select('cpu');
    assert.deepEqual(model.processList(rows, 'missing', 'rss').top.map(r => r.pid), [1, 2, 3, 4, 5, 6, 7, 8]);
    model.select('memory');
    model.devices(1, {}, rows);
    assert.ok(!model.view().info.some(([label]) => label.includes('进程')));
    assert.deepEqual(model.processList(rows, 'missing', 'cpu').top.map(r => r.pid), [11, 10, 9, 8, 7, 6, 5, 4]);
    model.select();
    assert.equal(model.processList(rows, '', 'rss').top.length, 7);
    assert.equal(model.processList(rows, 'missing', 'cpu').top.length, 0);
});

test('硬件详情只展示可用项，DDR 时钟由传输速率换算', () => {
    const model = new Details();
    model.select('cpu');
    model.cpuText = '50 °C · 3.20 GHz · 12.0 W';
    model.devices(1, {cpuName: 'Apple M2 Pro', cpuVolts: 1.181}, []);
    assert.equal(model.view().cpuName, 'Apple M2 Pro');
    assert.equal(model.view().note, model.cpuText + ' · 1.18 V');
    model.devices(2, {cpuVolts: 0}, []);
    assert.equal(model.view().note, model.cpuText);
    model.select('memory');
    for (const [data, expected] of [
        [{memoryType: 'DDR5', memoryMTs: 6800}, 'DDR5 · 3400 MHz · 6800 MT/s'],
        [{memoryType: 'DDR4', memoryMHz: 2667}, 'DDR4 · 2667 MHz'],
        [{memoryType: 'LPDDR5', memoryMTs: 6400}, 'LPDDR5 · 3200 MHz · 6400 MT/s'],
        [{memoryType: 'LPDDR5X'}, 'LPDDR5X'], [{memoryMTs: 5600}, '5600 MT/s'], [{}, ''],
    ]) {
        model.devices(3, data, []);
        assert.equal(model.view().note, expected);
    }
});
