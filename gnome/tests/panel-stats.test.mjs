import assert from 'node:assert/strict';
import path from 'node:path';
import {test} from 'node:test';
import {fileURLToPath, pathToFileURL} from 'node:url';

const directory = process.env.EXTENSION_DIR ??
    fileURLToPath(new URL('../panel-stats@lu5je0/', import.meta.url));
const {
    cpuCounters, cpuUsage, formatCpu, formatRate, memoryUsage, networkCounters, networkRates,
    packageWatts, ringColor, ringFrame, ringTargets,
} = await import(pathToFileURL(path.join(directory, 'stats.js')));

test('CPU 使用累计值的差，包含 nice 和中断，避免重复计算 guest', () => {
    const start = cpuCounters('cpu  200 0 300 1000 0 0 0 0 0 0\ncpu0 1 2 3\n');
    const end = cpuCounters('cpu  211 2 302 1080 2 1 1 1 4 1\ncpu0 1 2 3\n');
    assert.deepEqual(cpuUsage(start, end), {busy: 18, user: 13, system: 5});
    assert.equal(cpuUsage(null, start), null);
    assert.equal(cpuUsage(start, start), null);
    assert.equal(cpuUsage(end, start), null);
});

test('CPU 分项取整后之和与总使用率一致', () => {
    const usage = cpuUsage({user: 0, system: 0, idle: 0}, {user: 1, system: 1, idle: 1});
    assert.equal(usage.busy, 67);
    assert.equal(usage.user + usage.system, usage.busy);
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

test('CPU 标题按摄氏度、瓦、使用率排列，独立省略缺失的传感器', () => {
    assert.equal(formatCpu(18, 41600, 32.48), '42 °C  ·  32.5 W  ·  18%');
    assert.equal(formatCpu(0, 39000, null), '39 °C  ·  0%');
    assert.equal(formatCpu(100, null, 0), '0.0 W  ·  100%');
    assert.equal(formatCpu(undefined, NaN, Infinity), '–%');
});

test('双环保留各自的基础色，并在 60%、75%、90% 切换颜色', () => {
    for (const base of ['#63caff', '#65edbb']) {
        const percent = [0, 59, 60, 74, 75, 89, 90, 100];
        assert.deepEqual(percent.map(value => ringColor(value, base)), [
            base, base, '#ffda55', '#ffda55', '#ff983d', '#ff983d', '#ff534e', '#ff534e',
        ]);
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

test('内存按 MemAvailable 计算，缺失读数不显示虚假的满载', () => {
    assert.deepEqual(memoryUsage('MemTotal: 1000 kB\nMemFree: 5 kB\nMemAvailable: 540 kB\n'),
        {total: 1000, used: 460, percent: 46});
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

test('上传下载按字节每秒显示', () => {
    assert.equal(formatRate(0), '0 B/s');
    assert.equal(formatRate(320000), '320 KB/s');
    assert.equal(formatRate(8400000), '8.4 MB/s');
});
