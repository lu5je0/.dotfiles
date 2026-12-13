import assert from 'node:assert/strict';
import {test} from 'node:test';
import {cpuUsage, formatBytes, formatCpu, formatGpu, networkRates} from '../../shared/stats.ts';
import {
    cpuCounters, cpuMHz, memoryUsage, networkCounters, packageWatts,
} from '../panel-stats@lu5je0/linux.ts';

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
    assert.deepEqual(formatCpu(), ['–%', '– °C · – GHz · – W']);
    assert.deepEqual(formatCpu(18, 41600, null), ['18%', '42 °C · – GHz · – W']);
    assert.deepEqual(formatCpu(18, 41600, 32.48, 1852), ['18%', '42 °C · 1.85 GHz · 32.5 W']);
    assert.deepEqual(formatCpu(100, null, 0), ['100%', '– °C · – GHz · 0.0 W']);
    assert.deepEqual(formatCpu(0, NaN, Infinity, NaN), ['0%', '– °C · – GHz · – W']);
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
