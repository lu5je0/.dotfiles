import assert from 'node:assert/strict';
import {test} from 'node:test';
import {Details} from '../../shared/details.ts';
import {chartReader, cpuUsage, formatBytes, formatCpu, formatGpu, networkRates, ringTargets} from '../../shared/stats.ts';
import {
    chartMotion, cpuBars, cpuCounters, cpuMHz, diskCounters, memoryUsage, networkCounters, packageWatts, ringSteps, trafficLine,
} from '../panel-stats@lu5je0/linux.ts';

test('磁盘速率只统计同一物理整盘，按每扇区 512 字节计算', () => {
    const names = ['nvme0n1', 'nvme0n1p1', 'sda', 'sda1', 'dm-0', 'loop0', 'zram0'];
    const disks = diskCounters(names.map(name => `8 0 ${name} 0 0 2 0 0 0 4 0`).join('\n'));
    const count = {read: 1024, write: 2048};
    assert.deepEqual(disks, {sda: count, nvme0n1: count});
    const model = new Details();
    model.recordTotals(0, {sda: {read: 512, write: 1024}}, null);
    assert.equal(model.disk, null);
    model.recordTotals(5, disks, null);
    assert.deepEqual(model.disk, {read: 512 / 5, write: 1024 / 5});
});

test('CPU 使用累计值的差，包含 nice 和中断，避免重复计算 guest', () => {
    const start = cpuCounters('cpu  200 0 300 1000 0 0 0 0 0 0\ncpu0 1 2 3\n');
    const end = cpuCounters('cpu  211 2 302 1080 2 1 1 1 4 1\ncpu0 1 2 3\n');
    assert.deepEqual(cpuUsage(start, end), {busy: 18, user: 13, system: 5});
    assert.equal(cpuUsage(null, start), null);
    assert.equal(cpuUsage(start, start), null);
    assert.equal(cpuUsage(end, start), null);
});

test('CPU 封装功率使用实测间隔，能耗计数器回绕后仍能计算', () => {
    const start = {energy: 980_000_000, time: 1_000_000};
    const end = {energy: 4_000_000, time: 1_750_000};
    assert.equal(packageWatts(start, end, 1_000_000_000), 32);
    assert.equal(packageWatts(end, {energy: 25_250_000, time: 2_250_000}), 42.5);
    assert.equal(packageWatts(end, {energy: end.energy, time: 2_250_000}), 0);
});

test('首次采样、读取失败、时间过短或计数器重置时不显示功率', () => {
    const start = {energy: 12_000_000, time: 1_000_000};
    const end = {energy: 1_000_000, time: 1_500_000};
    assert.equal(packageWatts(null, start), null);
    assert.equal(packageWatts(start, null), null);
    assert.equal(packageWatts(start, {...end, time: 1_002_000}, 15_000_000), null);
    assert.equal(packageWatts(end, start), null);
    assert.equal(packageWatts(start, end), null);
    assert.equal(packageWatts(start, end, 1_000_000_000), null);
});

test('CPU 频率取有效核心的均值，缺少读数时保留单位', () => {
    assert.equal(cpuMHz('cpu MHz\t: 1500.00\ncpu MHz : 2500.5\ncpu MHz : 0\n'), 2000.25);
    assert.equal(cpuMHz('processor : 0\n'), null);
    assert.equal(formatCpu().detail, '– °C · – GHz · – W');
    assert.equal(formatCpu(18, 41600, null).detail, '42 °C · – GHz · – W');
    assert.deepEqual(formatCpu(18, 41600, 32.48, 1852), {busy: '18%', temperature: '42 °C', frequency: '1.85 GHz',
        power: '32.5 W', detail: '42 °C · 1.85 GHz · 32.5 W'});
    assert.equal(formatCpu(100, null, 0).detail, '– °C · – GHz · 0.0 W');
    assert.equal(formatCpu(0, NaN, Infinity, NaN).detail, '– °C · – GHz · – W');
});

test('核心柱按插槽和物理核分组，保留每个线程的占用，能效核单列', () => {
    const ids = [0, 1, 2, 3, 6];
    const info = ids.map(i => `processor : ${i}\nphysical id : ${i % 2}\ncore id : ${i === 6 ? 1 : 0}`).join('\n\n');
    const stat = n => ids.map(i => `cpu${i} ${n * i} 0 0 ${n * (10 - i)} 0 0 0 0`).join('\n');
    const bars = cpuBars(stat(1), stat(2), info, '4-6');
    assert.deepEqual(bars.map(b => b.busy), [0, 20, 10, 30, 60]);
    assert.deepEqual(bars.map(b => b.core), [0, 0, 1, 1, 2]);
    assert.deepEqual(bars.map(b => b.efficiency), [false, false, false, false, true]);
    assert.equal(cpuBars('', stat(2), '')[4].core, 4);
    assert.deepEqual(cpuBars('', '', ''), []);
});

test('内存按 MemAvailable 计算，缺失读数不显示虚假的满载', () => {
    assert.deepEqual(memoryUsage('MemTotal: 1000 kB\nMemFree: 5 kB\nMemAvailable: 540 kB\n'),
        {total: 1000 * 1024, used: 460 * 1024, percent: 46});
    assert.equal(memoryUsage('MemTotal: 1024 kB\n'), null);
    assert.equal(memoryUsage('MemTotal: 0 kB\nMemAvailable: 0 kB\n'), null);
});

function device(name, rx, tx) {
    return `  ${name}: ${rx} 0 0 0 0 0 0 0 ${tx} 0 0 0 0 0 0 0\n`;
}

const devices = text => networkCounters(text, name => name !== 'tun0');

test('网络按实际经过时间汇总物理接口，忽略回环及虚拟接口', () => {
    const first = devices(device('eth0', 1000, 1000) + device('wlan0', 0, 0));
    const next = devices(device('eth0', 2000, 1300) + device('wlan0', 500, 300) +
        device('tun0', 9999, 9999) + device('lo', 9999, 9999));
    assert.deepEqual([...next.keys()], ['eth0', 'wlan0']);
    assert.deepEqual(networkRates(first, next, 1.5), {down: 1000, up: 400});
});

test('网卡增删、计数器归零与首次采样不产生尖峰', () => {
    const first = devices(device('eth0', 100, 100) + device('wlan0', 9999, 9999));
    const next = devices(device('eth0', 0, 0) + device('eth1', 9999, 9999));
    assert.deepEqual(networkRates(first, next, 1), {down: 0, up: 0});
    assert.deepEqual(networkRates(undefined, first, 0), {down: 0, up: 0});
});

test('GPU 卡片固定显存、温度和功率的位置，保留零读数', () => {
    assert.deepEqual(formatGpu({busy: 0, vram: 2.5 * 1024 ** 3, temperature: 49500, watts: 51.4}),
        ['0%', '2.5 GiB', '50 °C', '51 W']);
    assert.deepEqual(formatGpu({watts: 0}), ['–%', '– GiB', '– °C', '0 W']);
    assert.deepEqual(formatGpu({}), ['–%', '– GiB', '– °C', '– W']);
    assert.equal(formatBytes(250 * 1024 ** 2), '250 MiB');
});

test('双环小幅变色减少重绘，圆头淡入和大幅变化保留完整动画', () => {
    const base = ringTargets(10, 20);
    assert.equal(ringSteps(base, ringTargets(11, 20), 1), 2);
    assert.equal(ringSteps(base, ringTargets(11, 20), 2), 4);
    assert.equal(ringSteps(base, ringTargets(10, 50), 1), 8);
    assert.equal(ringSteps(ringTargets(10, 59), ringTargets(10, 60), 1), 2);
    assert.equal(ringSteps(ringTargets(10, 75), ringTargets(10, 82), 1), 8);
    assert.equal(ringSteps(ringTargets(0, 10), ringTargets(1, 10), 1), 8);
});

test('图表只在横轴可整体变换时复用绘制结果，缩放纵轴或缺少中间帧时重新插值', () => {
    const read = chartReader();
    const points = Array.from({length: 10}, (_, i) => ({time: i, busy: i, user: i, system: 0}));
    assert.equal(chartMotion(read('cpu', points)), null);
    points.push({time: 10, busy: 10, user: 10, system: 0});
    const growing = chartMotion(read('cpu', points));
    assert.equal(growing.shift, 0);
    assert.equal(growing.scale, 10 / 9);
    points.shift();
    points.push({time: 11, busy: 11, user: 11, system: 0});
    const sliding = chartMotion(read('cpu', points));
    assert.ok(Math.abs(sliding.shift - 0.1) < 1e-6);
    points.push({time: 12, busy: 90, user: 90, system: 0});
    assert.equal(chartMotion(read('cpu', points)), null);
    points.push(...[13, 14].map(time => ({time, busy: 15, user: 15, system: 0})));
    assert.equal(chartMotion(read('cpu', points)), null);
});

test('磁盘按固定时间轴平移，横向偏移与采样间隔一致', () => {
    const read = chartReader();
    const data = [0, 2, 4].map(time => ({time, read: 3, write: 4}));
    read('disk', data);
    data.push({time: 9, read: 4, write: 3});
    const motion = chartMotion(read('disk', data));
    assert.ok(Math.abs(motion.shift - 5 / 60) < 1e-6);
    data.push({time: 10, read: 5, write: 3});
    assert.equal(chartMotion(read('disk', data)), null);
});

test('磁盘左侧线段裁剪后仍可平移，量程变化时重新绘制', () => {
    const model = new Details();
    const read = chartReader();
    const tick = time => {
        model.recordTotals(time, {disk: {read: Math.min(time, 5) * 400, write: time * 200}}, null);
        return chartMotion(read('disk', model.diskHistory));
    };
    for (let time = 0; time <= 65; time += 5)
        tick(time);
    // 左端读速从 400 降到 320，量程改变。下一帧仍在同一量程内。
    assert.equal(tick(66), null);
    assert.ok(Math.abs(tick(66.5).shift - 0.5 / 60) < 1e-6);
});

test('NetHogs 同时读取 TCP 和 UDP，兼容带空格的名字和未归属流量', () => {
    assert.deepEqual(trafficLine('/usr/bin/My App/123/1000\t1.5\t2'), {name: 'My App', pid: 123, up: 1536, down: 2048});
    assert.equal(trafficLine('unknown UDP/0/0 0 1').name, '未归属');
    assert.equal(trafficLine('unknown TCP/0/0 0 0'), null);
    assert.equal(trafficLine('Refreshing:'), null);
});
