import assert from 'node:assert/strict';
import {test} from 'node:test';
import {createModel} from './model.ts';
import * as stats from '../shared/stats.ts';

const card = (model, key) => model.cards().find(item => item.key === key);

function checkCpu(model, expected) {
    const {value, leading, detail} = card(model, 'cpu');
    const [temperature, frequency, power] = expected.split(' · ');
    assert.equal(value, '–% · ' + frequency);
    assert.equal(leading, temperature);
    assert.equal(detail, power);
}

function gpuFooter(model) {
    const {leading, center, detail} = card(model, 'gpu');
    return [leading, center, detail];
}

test('核心柱按性能核、能效核排列，切页保留读数，缺少类型时按逻辑 CPU 顺序显示', () => {
    const model = createModel();
    const counters = busy => ({user: busy, system: 0, idle: 100 - busy});
    const coreTypes = ['E', 'P', 'P'];
    model.details({cores: [0, 0, 0].map(() => ({user: 0, system: 0, idle: 0})), coreTypes}, 1);
    const sample = {cores: [20, 80, 40].map(counters), coreTypes};
    model.details(sample, 2);
    const bars = card(model, 'cpu').cores;
    assert.deepEqual(bars.map(b => [b.busy, b.efficiency]), [[80, false], [40, false], [20, true]]);
    assert.equal(model.cards('usage').find(c => c.key === 'cpu').cores, undefined);
    model.select('cpu');
    assert.deepEqual(model.view().cores, bars);
    model.resetDetails();
    assert.deepEqual(card(model, 'cpu').cores, []);
    model.details({cores: sample.cores}, 3);
    assert.deepEqual(card(model, 'cpu').cores.map(b => b.busy), [0, 0, 0]);
    const cores = sample.cores.map((c, i) => ({...c, user: c.user + i, idle: c.idle + 10 - i}));
    model.details({cores, coreTypes: ['P']}, 4);
    assert.deepEqual(card(model, 'cpu').cores.map(b => b.busy), [0, 10, 20]);
});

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

test('切换深浅底时使用对应的共享双环配色', () => {
    const model = createModel();
    const original = stats.ringTargets(36, 54);
    assert.deepEqual(model.targets(36, 54), original);
    model.prefs.statusTheme = 'white';
    assert.deepEqual(model.targets(36, 54), stats.ringTargets(36, 54, 'white'));
    assert.deepEqual(model.targets(60, 90), stats.ringTargets(60, 90));
    model.prefs.statusTheme = 'dark';
    assert.deepEqual(model.targets(36, 54), original);
});

test('双环和卡片使用相同的 CPU 与内存百分比', () => {
    const model = createModel();
    const first = {user: 1, system: 1, idle: 1};
    const memory = {used: 1024 ** 3, total: 2 * 1024 ** 3, percent: 50};
    assert.equal(model.usage({cpu: first, memory}, 1, 0, false).label, 'CPU –%，内存 50%');
    const panel = model.usage({cpu: {user: 3, system: 2, idle: 8}, memory}, 2, 1, true);
    assert.equal(panel.label, 'CPU 30%，内存 50%');
    assert.equal(card(model, 'cpu').value, '30% · – GHz');
    assert.equal(card(model, 'memory').detail, '1.0 / 2.0 GiB');
    assert.equal(model.targets(panel.cpu, panel.memory).length, 2);
});

test('切换网卡、关闭监控项和重新开启时不产生流量尖峰', () => {
    const model = createModel({visible: {cpu: false, memory: false}});
    const network = rx => ({en0: {rx, tx: 300}});
    model.usage({network: network(100)}, 1, 0, false);
    model.usage({network: network(600)}, 1.5, 0, false);
    assert.match(card(model, 'network').leading, /1.0 KB\/s/);
    model.toggle('network');
    assert.equal(card(model, 'network'), undefined);
    assert.deepEqual(model.plan(5, false), {network: false, disk: true, gpu: true});
    assert.equal(model.plan(1, true).network, false);
    model.toggle('network');
    model.usage({network: network(20000)}, 2, 0, false);
    assert.equal(card(model, 'network').leading, '↓ 0 B/s');
    model.usage({network: network(21000)}, 64, 0, false);
    assert.equal(card(model, 'network').chart.lines.length, 0);
});

test('仅在已连接的 Wi-Fi 缺少名称时标记授权入口，重新采样后显示实际名称', () => {
    const model = createModel();
    model.select('network');
    const ethernet = {name: 'en3', wifi: false, speed: 1000};
    const wifi = {name: 'en0', wifi: true};
    model.details({links: [ethernet, wifi]}, 1);
    assert.equal(model.view().missingSsidRow, -1);
    model.details({links: [ethernet, {...wifi, speed: 1200}]}, 2);
    const {info, missingSsidRow, infoDividers} = model.view();
    assert.equal(missingSsidRow, infoDividers[0] + 1);
    assert.deepEqual(info[missingSsidRow], ['网络名称', '–']);
    model.details({links: [ethernet, {...wifi, speed: 1200, ssid: '工作室 Wi-Fi'}]}, 3);
    assert.equal(model.view().missingSsidRow, -1);
    assert.deepEqual(model.view().info[missingSsidRow], ['网络名称', '工作室 Wi-Fi']);
    model.details({links: [{...wifi, signal: -52}]}, 4);
    assert.equal(model.view().missingSsidRow, 1);
    model.select('network', false);
    assert.equal(model.view().missingSsidRow, -1);
});

test('网速卡片与详情使用相同的颜色、方向和量程，累计流量先下载后上传', () => {
    const model = createModel();
    model.usage({network: {en0: {rx: 0, tx: 0}}}, 1, 1, true);
    model.usage({network: {en0: {rx: 4096, tx: 2048}}}, 2, 2, true);
    const tile = card(model, 'network');
    model.select('network');
    model.details({links: [{name: 'en0', wifi: true}]}, 2);
    const data = model.view();
    assert.equal(tile.leading, data.primary);
    assert.equal(tile.detail, data.secondary);
    assert.deepEqual(data.info.at(-1), ['网卡累计', '↓ 4 KiB    ↑ 2 KiB']);
    assert.deepEqual(tile.chart.lines.map(line => line.color), [data.tint, data.other]);
    assert.deepEqual(tile.chart.lines.map(line => line.points.at(-1)), data.chart.lines.map(line => line.points.at(-1)));
});

test('磁盘按设备和真实时间差计算，跨开合保留历史，关闭卡片才清空基线', () => {
    const model = createModel();
    const drive = bytes => ({read: bytes, write: 50});
    model.details({disks: {a: drive(200)}}, 10);
    model.details({disks: {a: drive(4200), b: drive(99000)}, gpu: 0}, 12);
    assert.equal(card(model, 'disk').value, '2.0 KB/s');
    assert.equal(card(model, 'gpu').value, '0%');
    model.resetDetails();
    model.totals({disks: {a: drive(14200)}, gpu: 15}, 17);
    assert.equal(card(model, 'disk').value, '2.0 KB/s');
    assert.equal(card(model, 'gpu').value, '15%');
    model.details({disks: {a: drive(15000)}}, 17.01);
    assert.equal(card(model, 'disk').value, '2.0 KB/s');
    model.details({disks: {a: drive(16200)}, gpu: 25}, 18);
    assert.equal(card(model, 'disk').value, '2.0 KB/s');
    for (const key of ['disk', 'gpu']) {
        model.select(key);
        assert.equal(model.view().chart.lines[0].points.length, 3);
        model.toggle(key);
        model.toggle(key);
    }
    model.details({disks: {a: drive(100000)}}, 19);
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
    checkCpu(model, '– °C · – GHz · – W');
    model.usage({network: {en0: {label: 'Wi-Fi', rx: 1, tx: 3}}}, 1, 1, true);
    assert.equal(card(model, 'network').value, 'Wi-Fi');
    model.toggle('fan');
    assert.equal(model.cards().length, 5);
});

test('进程按占用排序，短条按当前列表最高值等比缩放', () => {
    const model = createModel();
    const processes = Array.from({length: 12}, (_, i) =>
        ({name: 'Test', pid: i + 1, start: 1, seconds: 0, rss: (i + 1) * 1024}));
    model.details({processes}, 1);
    const count = model.processRowCount(248);
    const rows = model.processes('', 'rss', count);
    assert.equal(model.count(), 12);
    assert.equal(rows.length, 8);
    assert.equal(rows[7].pid, 5);
    assert.equal(rows[0].width, model.panel.processBarWidth);
    assert.equal(rows[6].width, model.panel.processBarWidth / 2);
    assert.equal(model.processes('6', 'rss')[0].width, model.panel.processBarWidth);
    assert.equal(rows[6].value, '6 KiB');
    assert.equal(model.processes('', 'cpu')[0].width, 0);
    assert.equal(model.processRowCount(246), 7);
    assert.equal(model.processRowCount(334), 10);
    model.select('cpu');
    assert.equal(model.processRowCount(334), 8);
});

test('CPU 和 GPU 各自按能量差和采样时间计算功率，收起后重建基线', () => {
    const model = createModel();
    const sensors = {cpuTemperature: 41600, gpuTemperature: 38870, gpu: 0, gpuMemory: 2 ** 30};
    model.details({...sensors, energyTime: 2, cpuJoules: 10, gpuJoules: 3}, 3);
    checkCpu(model, '42 °C · – GHz · – W');
    model.details({...sensors, cpuMHz: 1868, energyTime: 4, cpuJoules: 13, gpuJoules: 3.8}, 4);
    checkCpu(model, '42 °C · 1.87 GHz · 1.5 W');
    assert.deepEqual(gpuFooter(model), ['39 °C', '1.0 GiB', '0.4 W']);
    model.details({energyTime: 5, cpuJoules: 1}, 5);
    checkCpu(model, '– °C · 1.87 GHz · – W');
    assert.deepEqual(gpuFooter(model), ['– °C', '– GiB', '– W']);
    model.resetDetails();
    model.details({energyTime: 10, cpuJoules: 21}, 10);
    checkCpu(model, '– °C · 1.87 GHz · – W');
});

test('重新打开时总览与详情沿用上次频率，首个有效读数立即替换缓存', () => {
    const model = createModel();
    model.details({cpuMHz: 2160, cpuTemperature: 41000}, 1);
    model.resetDetails();
    model.select('cpu');
    const check = expected => {
        checkCpu(model, expected);
        assert.equal(model.view().note, expected);
    };
    check('– °C · 2.16 GHz · – W');
    model.details({cpuTemperature: 45000}, 60);
    check('45 °C · 2.16 GHz · – W');
    model.details({cpuMHz: 3010, cpuTemperature: 46000}, 61);
    check('46 °C · 3.01 GHz · – W');
    model.details({}, 62);
    check('– °C · 3.01 GHz · – W');
});

test('无效频率不能覆盖缓存，连续缺失三次或关闭 CPU 监控时清空', () => {
    const model = createModel();
    model.details({cpuMHz: 2350}, 1);
    model.details({cpuMHz: 0}, 2);
    model.details({cpuMHz: NaN}, 3);
    checkCpu(model, '– °C · 2.35 GHz · – W');
    model.details({cpuMHz: Infinity}, 4);
    checkCpu(model, '– °C · – GHz · – W');
    model.details({cpuMHz: 2480}, 5);
    checkCpu(model, '– °C · 2.48 GHz · – W');
    model.toggle('cpu');
    model.toggle('cpu');
    checkCpu(model, '– °C · – GHz · – W');
});

test('风扇区分停转和缺失，多风扇取最高值并绘制历史', () => {
    const model = createModel();
    model.details({fans: [0]}, 1);
    assert.equal(card(model, 'fan').value, '0 RPM');
    model.details({fans: [1460, 1200]}, 2);
    assert.equal(card(model, 'fan').value, '1460 RPM');
    assert.deepEqual(card(model, 'fan').chart.lines[0].points, [[0, 1], [1, 0]]);
    model.resetDetails();
    model.details({fans: []}, 3);
    assert.equal(card(model, 'fan').value, '– RPM');
    assert.deepEqual(card(model, 'fan').chart.lines, []);
});

test('启动缺少 CPU 差值时，下一次有效读数能从空环过渡到目标', () => {
    const model = createModel();
    const sample = (user, idle) => model.usage({
        cpu: {user, system: 0, idle}, memory: {used: 67, total: 100},
    }, user, 0, false);
    const a = sample(1, 1), b = sample(13, 89);
    assert.equal(a.cpu, undefined);
    assert.equal(b.cpu, 12);
    const from = model.targets(a.cpu, a.memory), to = model.targets(b.cpu, b.memory);
    assert.equal(from[0].sweep, 0);
    assert.ok(to[0].sweep > 0);
    assert.deepEqual(from[1], to[1]);
});

test('双环目标弧长逐点变化，90% 前颜色随负载变化', () => {
    const model = createModel();
    for (let i = 0; i < 100; i++) {
        const before = model.targets(i, 100 - i);
        const after = model.targets(i + 1, 99 - i);
        assert.ok(after[0].sweep > before[0].sweep);
        assert.ok(after[1].sweep < before[1].sweep);
        if (i < 90)
            assert.notDeepEqual(before[0].color, after[0].color);
        if (100 - i <= 90)
            assert.notDeepEqual(before[1].color, after[1].color);
    }
});

test('两路采样分别传递有变化的折线，首次构建仍有整套图表', () => {
    const model = createModel();
    const keys = update => model.cards(update).filter(c => c.chart).map(c => c.key);
    assert.deepEqual(keys('usage'), ['network']);
    assert.deepEqual(keys('details'), ['disk', 'fan']);
    assert.deepEqual(keys(), ['network', 'disk', 'fan']);
});

test('nettop 同一 PID 多行合计，重进时不跨会话差分', () => {
    const model = createModel();
    model.select('network', false);
    model.details({traffic: ',bytes_in,bytes_out,\nSafari.H.42,100,300,\n'}, 1);
    assert.equal(model.view().rows.length, 0);
    model.details({traffic: '12:13:45.1,Safari.H.42,200,310,\nSafari.H.42,100,50,\n'}, 3);
    assert.deepEqual(model.view().rows, [['Safari.H', '42', '100 B/s', '30 B/s']]);
    model.select('network', true);
    model.select('network', false);
    model.details({traffic: 'Safari.H.42,900,900,'}, 5);
    assert.equal(model.view().rows.length, 0);
});

test('即使隐藏总览进程区，详情也展示硬件读数和独立的进程排行', () => {
    const model = createModel({visible: {processes: false}});
    const processes = time => Array.from({length: 10}, (_, i) =>
        ({name: 'App', pid: 10 + i, start: 1, seconds: (10 - i) * time / 10, rss: (i + 1) * 1024}));
    model.select('cpu');
    model.details({processes: processes(1)}, 1);
    model.details({processes: processes(2), cpuName: 'Apple M2 Pro', cpuVolts: 1.18, cpuMHz: 3240}, 2);
    assert.equal(model.view().cpuName, 'Apple M2 Pro');
    assert.equal(model.view().note, '– °C · 3.24 GHz · – W · 1.18 V');
    const cpu = model.processes('unrelated', 'rss');
    assert.equal(cpu.length, 8);
    assert.equal(cpu[0].pid, 10);
    assert.equal(cpu[0].value, '100.0%');
    model.select('memory');
    model.details({processes: processes(3), memoryType: 'LPDDR5', memoryMTs: 6400}, 3);
    assert.equal(model.view().note, 'LPDDR5 · 3200 MHz · 6400 MT/s');
    const memory = model.processes('unrelated', 'cpu');
    assert.equal(memory.length, 8);
    assert.equal(memory[0].pid, 19);
    assert.equal(memory[0].value, '10 KiB');
    assert.equal(memory[0].width, model.panel.processBarWidth);
    model.select();
    assert.equal(model.processes('unrelated', 'rss').length, 0);
});

test('联动内存和压缩内存变化时，两次回调之间的应用内存不会跳动', () => {
    const model = createModel();
    const gib = 1024 ** 3;
    model.select('memory');
    function usage(time, wired, compressed) {
        const breakdown = {wired: wired * gib, compressed: compressed * gib, cached: 3 * gib};
        const memory = {used: (10 + wired + compressed) * gib, total: 32 * gib, breakdown};
        model.usage({memory}, time, time, true);
    }
    usage(1, 4, 2);
    model.details({pressure: 1, swap: 0}, 1);
    assert.deepEqual(model.view().info[1], ['应用内存', '10.0 GiB']);
    usage(2, 5, 3);
    const next = model.view();
    assert.equal(next.secondary, '18.0 / 32.0 GiB');
    assert.deepEqual(next.info.slice(1, 5), [
        ['应用内存', '10.0 GiB'], ['联动内存', '5.0 GiB'], ['已压缩', '3.0 GiB'], ['文件缓存', '3.0 GiB'],
    ]);
    model.details({pressure: 2, swap: gib}, 2);
    assert.deepEqual(model.view().info.slice(1, 5), next.info.slice(1, 5));
    assert.equal(model.view().chart.lines[0].points.length, 2);
});

test('内存压力使用系统等级，独立于占用率，并绘制单独曲线', () => {
    const model = createModel();
    model.select('memory');
    model.usage({memory: {used: 90, total: 100, breakdown: {wired: 10, compressed: 5, cached: 2}}}, 1, 1, true);
    for (const pressure of [1, 2, 3])
        model.details({pressure}, pressure);
    const data = model.view();
    assert.equal(data.primary, '90%');
    assert.deepEqual(data.info[0], ['内存压力', '严重']);
    assert.equal(data.chart.ticks.length, 5);
    assert.deepEqual(data.pressure.ticks, []);
    assert.equal(data.pressure.lines[0].points.length, 3);
});

test('重新打开时立即显示双环历史，隐藏卡片后清空，网络默认进入连接信息', () => {
    const model = createModel();
    const tick = (time, open) => model.usage({
        cpu: {user: time, system: 0, idle: time}, memory: {used: 25, total: 100},
    }, time, time, open);
    tick(1, false);
    tick(2, true);
    model.resetDetails();
    tick(3, false);
    model.select('cpu');
    assert.equal(model.view().chart.lines[0].points.length, 2);
    for (const key of ['cpu', 'memory']) {
        model.select(key);
        assert.equal(model.view().chart.time, 3);
        assert.ok(model.view().chart.lines.length);
        model.toggle(key);
    }
    tick(4, false);
    for (const key of ['cpu', 'memory']) {
        model.toggle(key);
        model.select(key);
        assert.equal(model.view().chart.lines.length, 0);
    }
    model.select('network');
    assert.equal(model.view().table, false);
    model.select('network', false);
    assert.equal(model.view().table, true);
    model.select();
    model.select('network');
    assert.equal(model.view().table, false);
});
