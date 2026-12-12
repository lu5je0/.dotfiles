import assert from 'node:assert/strict';
import path from 'node:path';
import {test} from 'node:test';
import {fileURLToPath, pathToFileURL} from 'node:url';

const directory = process.env.EXTENSION_DIR ??
    fileURLToPath(new URL('../panel-stats@lu5je0/', import.meta.url));
const {cpuCounters, cpuUsage, formatRate, memoryUsage, networkCounters, networkRates, ringColor} =
    await import(pathToFileURL(path.join(directory, 'stats.js')));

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

test('双环保留各自的基础色，并在 60%、75%、90% 切换颜色', () => {
    for (const base of ['#63caff', '#65edbb']) {
        const percent = [0, 59, 60, 74, 75, 89, 90, 100];
        assert.deepEqual(percent.map(value => ringColor(value, base)), [
            base, base, '#ffda55', '#ffda55', '#ff983d', '#ff983d', '#ff534e', '#ff534e',
        ]);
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
