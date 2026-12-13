import type {Network} from '../../shared/types.ts';
import {memorySample} from '../../shared/stats.ts';

export function cpuCounters(stat: string) {
    // guest 和 guest_nice 已包含在 user 和 nice 中。
    const [user, nice, system, idle, wait, irq, softirq, steal] =
        stat.slice(0, stat.indexOf('\n')).trim().split(/\s+/).slice(1, 9).map(Number);
    return {user: user + nice, system: system + irq + softirq + steal, idle: idle + wait};
}

export function cpuMHz(info: string) {
    const values = Array.from(info.matchAll(/^cpu MHz\s*:\s*([\d.]+)/gm), m => Number(m[1]))
        .filter(mhz => mhz > 0 && Number.isFinite(mhz));
    return values.length ? values.reduce((sum, mhz) => sum + mhz, 0) / values.length : null;
}

export type EnergySample = {time: number; energy: number};

export function packageWatts(before: EnergySample | null | undefined, after: EnergySample | null, range?: number | null) {
    // 菜单可能恰好在定时采样前打开，跳过太短的首次间隔。
    if (!before || !after || after.time - before.time < 100_000)
        return null;

    // RAPL 的能量单位为 µJ，单调时钟单位为 µs，两者差值相除即为 W。
    let delta = after.energy - before.energy;
    if (delta < 0) {
        // 只有从计数器高位回到低位才按回绕处理，避免重置时产生尖峰。
        if (range == null || !(range >= before.energy) || delta + range > range / 2)
            return null;
        delta += range;
    }
    return delta / (after.time - before.time);
}

export function memoryUsage(meminfo: string) {
    const total = Number(meminfo.match(/^MemTotal:\s+(\d+)/m)?.[1]);
    const available = Number(meminfo.match(/^MemAvailable:\s+(\d+)/m)?.[1]);
    return memorySample((total - available) * 1024, total * 1024);
}

export function networkCounters(dev: string, include: (name: string) => boolean) {
    const counters: Network = new Map();
    for (const line of dev.split('\n')) {
        const index = line.lastIndexOf(':');
        if (index < 0)
            continue;

        const name = line.slice(0, index).trim();
        if (name === 'lo' || !include(name))
            continue;

        const fields = line.slice(index + 1).trim().split(/\s+/);
        counters.set(name, {rx: Number(fields[0]), tx: Number(fields[8])});
    }
    return counters;
}
