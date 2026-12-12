export function cpuCounters(stat) {
    // guest 和 guest_nice 已包含在 user 和 nice 中。
    const [user, nice, system, idle, wait, irq, softirq, steal] =
        stat.slice(0, stat.indexOf('\n')).trim().split(/\s+/).slice(1, 9).map(Number);
    return {user: user + nice, system: system + irq + softirq + steal, idle: idle + wait};
}

export function cpuUsage(before, after) {
    if (!before)
        return null;

    const user = after.user - before.user;
    const system = after.system - before.system;
    const total = user + system + Math.max(0, after.idle - before.idle);
    if (user < 0 || system < 0 || !(total > 0))
        return null;

    const busy = Math.round(100 * (user + system) / total);
    const kernel = Math.round(100 * system / total);
    return {busy, user: busy - kernel, system: kernel};
}

export function packageWatts(before, after, range) {
    // 菜单可能恰好在定时采样前打开，跳过太短的首次间隔。
    if (!before || !after || after.time - before.time < 100_000)
        return null;

    // RAPL 的能量单位为 µJ，单调时钟单位为 µs，两者差值相除即为 W。
    let delta = after.energy - before.energy;
    if (delta < 0) {
        // 只有从计数器高位回到低位才按回绕处理，避免重置时产生尖峰。
        if (!(range >= before.energy) || delta + range > range / 2)
            return null;
        delta += range;
    }
    return delta / (after.time - before.time);
}

export function formatCpu(busy, temperature, watts) {
    return [
        `${Number.isFinite(temperature) ? Math.round(temperature / 1000) : '–'} °C`,
        `${Number.isFinite(watts) ? watts.toFixed(1) : '–'} W`,
        `${busy ?? '–'}%`,
    ];
}

export function memoryUsage(meminfo) {
    const total = Number(meminfo.match(/^MemTotal:\s+(\d+)/m)?.[1]);
    const available = Number(meminfo.match(/^MemAvailable:\s+(\d+)/m)?.[1]);
    if (!(total > 0 && available >= 0 && available <= total))
        return null;

    const used = total - available;
    return {used, total, percent: Math.round(100 * used / total)};
}

export function ringColor(percent, baseColor) {
    if (percent >= 90)
        return '#ff534e';
    if (percent >= 75)
        return '#ff983d';
    if (percent >= 60)
        return '#ffda55';
    return baseColor;
}

export const RING_WIDTH = 2.2;

export function ringTargets(cpu, memory) {
    function target(radius, percent, baseColor) {
        // 先算出端点再做插值，满载时也能平滑闭合圆头之间的缺口。
        const turn = 2 * Math.PI;
        const sweep = percent === 100 ? turn : (turn - RING_WIDTH / radius) * percent / 100;
        const rgb = Number.parseInt(ringColor(percent, baseColor).slice(1), 16);
        return {radius, sweep, color: [rgb >> 16, (rgb >> 8) & 255, rgb & 255]};
    }

    return [target(6.85, cpu ?? 0, '#63caff'), target(3.55, memory ?? 0, '#65edbb')];
}

export function ringFrame(from, to, progress) {
    if (progress >= 1)
        return to;

    const eased = 1 - (1 - progress) ** 2;
    const mix = (a, b) => a + (b - a) * eased;
    return to.map(({radius, sweep, color}, i) => ({
        radius,
        sweep: mix(from[i].sweep, sweep),
        color: color.map((channel, j) => mix(from[i].color[j], channel)),
    }));
}

export function networkCounters(dev, include) {
    const counters = new Map();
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

export function networkRates(before, after, seconds) {
    let up = 0;
    let down = 0;
    if (seconds > 0) {
        for (const [name, {rx, tx}] of after) {
            const previous = before.get(name);
            if (previous) {
                down += Math.max(0, rx - previous.rx);
                up += Math.max(0, tx - previous.tx);
            }
        }
        up /= seconds;
        down /= seconds;
    }
    return {up, down};
}

export function formatRate(bytes) {
    const units = ['B/s', 'KB/s', 'MB/s', 'GB/s'];
    let unit = 0;
    while (bytes >= 1000 && unit < units.length - 1) {
        bytes /= 1000;
        unit++;
    }
    return `${bytes.toFixed(unit && bytes < 100 ? 1 : 0)} ${units[unit]}`;
}

export function formatBytes(bytes) {
    if (!Number.isFinite(bytes))
        return '–';
    if (bytes >= 1024 ** 3)
        return `${(bytes / 1024 ** 3).toFixed(1)} GiB`;
    if (bytes >= 1024 ** 2)
        return `${Math.round(bytes / 1024 ** 2)} MiB`;
    return `${Math.round(bytes / 1024)} KiB`;
}

export function formatGpu(gpu) {
    const {busy, vram, temperature, watts} = gpu;
    return [
        `${busy ?? '–'}%`,
        Number.isFinite(vram) ? formatBytes(vram) : '– GiB',
        `${Number.isFinite(temperature) ? Math.round(temperature / 1000) : '–'} °C`,
        `${Number.isFinite(watts) ? Math.round(watts) : '–'} W`,
    ];
}

export function topProcesses(rows, query, sort, count) {
    const term = query.trim().toLowerCase();
    return rows.filter(row => !term || String(row.pid).includes(term) ||
        row.name.toLowerCase().includes(term) || row.title?.toLowerCase().includes(term))
        .sort((a, b) => (b[sort] ?? -1) - (a[sort] ?? -1) || b.rss - a.rss || a.pid - b.pid)
        .slice(0, count);
}

export const SECTIONS = {
    cpu: 'CPU', memory: '内存', network: '网络', disk: '磁盘', gpu: 'GPU', fan: '风扇', processes: '进程',
};
export const WORKER_SECTIONS = ['disk', 'gpu', 'fan', 'processes'];

export function preferences(saved) {
    return {
        interval: [1, 2, 5].includes(saved?.interval) ? saved.interval : 1,
        visible: Object.fromEntries(Object.keys(SECTIONS).map(key => [key, saved?.visible?.[key] !== false])),
    };
}

export function samplingPlan(visible, panelDue, open) {
    return {
        cpu: panelDue || visible.cpu,
        memory: panelDue || (open && visible.memory),
        network: visible.network,
        sensors: open && visible.cpu,
    };
}
