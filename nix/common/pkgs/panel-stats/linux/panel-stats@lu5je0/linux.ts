import type {Plot} from '../../shared/stats.ts';
import type {DiskCounters, Network, Ring} from '../../shared/types.ts';
import {coreBars, cpuUsage, memorySample} from '../../shared/stats.ts';

export function cpuCounters(stat: string) {
    // guest 和 guest_nice 已包含在 user 和 nice 中。
    const [user, nice, system, idle, wait, irq, softirq, steal] =
        stat.split('\n', 1)[0].trim().split(/\s+/).slice(1, 9).map(Number);
    return {user: user + nice, system: system + irq + softirq + steal, idle: idle + wait};
}

export function cpuBars(previous: string, current: string, info: string, atomCPUs = '') {
    const efficiency = new Set<number>();
    for (const match of atomCPUs.matchAll(/(\d+)(?:-(\d+))?/g)) {
        for (let i = Number(match[1]); i <= Number(match[2] ?? match[1]); i++)
            efficiency.add(i);
    }
    const topology = new Map<number, string>();
    for (const block of info.split(/\n\n/)) {
        const cpu = /^processor\s*:\s*(\d+)/m.exec(block)?.[1];
        const socket = /^physical id\s*:\s*(\d+)/m.exec(block)?.[1];
        const core = /^core id\s*:\s*(\d+)/m.exec(block)?.[1];
        if (cpu && socket && core)
            topology.set(Number(cpu), socket + ':' + core);
    }
    const counters = (stat: string) => new Map(Array.from(stat.matchAll(/^cpu(\d+)\s+.+$/gm),
        m => [Number(m[1]), cpuCounters(m[0])]));
    const before = counters(previous);
    const fast = new Map<string | number, number[]>(), efficient = new Map<string | number, number[]>();
    for (const [cpu, after] of counters(current)) {
        const groups = efficiency.has(cpu) ? efficient : fast;
        const key = topology.get(cpu) ?? cpu;
        const group = groups.get(key) ?? [];
        group.push(cpuUsage(before.get(cpu), after)?.busy ?? 0);
        groups.set(key, group);
    }
    return coreBars([...fast.values(), ...efficient.values()], fast.size);
}

export function diskCounters(text: string) {
    const disks: DiskCounters = {};
    for (const line of text.split('\n')) {
        const fields = line.trim().split(/\s+/);
        // 只取物理整盘，排除分区和设备映射层。内核以 512 字节扇区计数。
        if (fields.length < 10 || !/^(?:nvme\d+n\d+|[sv]d[a-z]+|xvd[a-z]+|mmcblk\d+)$/.test(fields[2]))
            continue;
        const read = Number(fields[5]) * 512, write = Number(fields[9]) * 512;
        if (Number.isFinite(read + write))
            disks[fields[2]] = {read, write};
    }
    return disks;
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

// 弧长和颜色小幅变化时减少重绘，圆头淡入淡出仍使用完整帧数。
export function ringSteps(from: Ring[], to: Ring[], scale: number) {
    let steps = 2;
    for (const [i, ring] of to.entries()) {
        const previous = from[i];
        if ((ring.sweep === 0) !== (previous.sweep === 0))
            return 8;
        const distance = Math.abs(ring.sweep - previous.sweep) * ring.radius * scale;
        const colorDelta = Math.max(...ring.color.map((c, j) => Math.abs(c - previous.color[j])));
        steps = Math.max(steps, Math.ceil(distance / 0.25), Math.ceil(colorDelta / 4));
    }
    return Math.min(8, steps);
}

// 新增一个点且纵轴没变时，整条曲线可共用一次横向变换。
// 历史未填满时压缩横轴，滚动窗口则保留即将移出左侧的点，交给视口裁剪。
export function chartMotion(plot: Plot) {
    const first = plot.lines[0];
    if (!first?.from || first.points.length < 3)
        return null;
    const end = first.points.length - 2;
    const step = 1 - first.points[end][0];
    if (step <= 0 || step > 0.2 || first.from[end][0] !== 1 || first.from[end - 1][0] === 1)
        return null;
    // 裁剪后首点也会停在左边界，用下一个点区分压缩和平移。
    const growing = first.points[1][0] > 0 && Math.abs(first.points[1][0] - first.from[1][0] * (1 - step)) < 1e-6;
    for (const {points, from} of plot.lines) {
        if (!from)
            return null;
        for (let i = 0; i <= end; i++) {
            const x = growing ? from[i][0] * (1 - step) : from[i][0] - step;
            if (x < 0 && points[i][0] === 0) {
                const next = points[i + 1][0];
                if (next > 0) {
                    const y = from[i][1] + (from[i + 1][1] - from[i][1]) * (-x / (next - x));
                    if (Math.abs(points[i][1] - y) > 1e-6)
                        return null;
                }
                continue;
            }
            if (Math.abs(points[i][0] - x) > 1e-6 || points[i][1] !== from[i][1])
                return null;
        }
    }
    return growing ? {scale: 1 / (1 - step), shift: 0} : {scale: 1 + step, shift: step};
}

// NetHogs -t -b 的末两列为 KiB/s。路径和进程名可能含空格或斜线。
export function trafficLine(line: string) {
    const match = line.match(/^(.*)\/(\d+)\/\d+\s+([\d.]+)\s+([\d.]+)\s*$/);
    if (!match)
        return null;
    const pid = Number(match[2]);
    const up = Number(match[3]) * 1024, down = Number(match[4]) * 1024;
    if (!Number.isFinite(up + down) || !(up || down))
        return null;
    return {pid, name: pid ? match[1].split('/').at(-1)! : '未归属', up, down};
}
