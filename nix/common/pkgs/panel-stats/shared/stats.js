export function cpuUsage(before, after) {
    if (!before || !after)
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

export function ringTargets(cpu, memory, statusTheme = 'dark') {
    function target(radius, percent, baseColor) {
        // 先算出端点再做插值，满载时也能平滑闭合圆头之间的缺口。
        const turn = 2 * Math.PI;
        const sweep = percent === 100 ? turn : (turn - RING_WIDTH / radius) * percent / 100;
        const rgb = Number.parseInt(ringColor(percent, baseColor).slice(1), 16);
        return {radius, sweep, color: [rgb >> 16, (rgb >> 8) & 255, rgb & 255]};
    }

    const light = statusTheme === 'white';
    const green = '#00ad76';
    return [
        target(6.85, cpu ?? 0, light ? green : '#63caff'),
        target(3.55, memory ?? 0, light ? green : '#65edbb'),
    ];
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

export function networkRates(before, after, seconds) {
    let up = 0;
    let down = 0;
    if (before && seconds > 0) {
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

export function formatCpu(busy, temperature, watts) {
    return [
        `${Number.isFinite(temperature) ? Math.round(temperature / 1000) : '–'} °C`,
        `${Number.isFinite(watts) ? watts.toFixed(1) : '–'} W`,
        `${busy ?? '–'}%`,
    ];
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
export const INTERVALS = [1, 2, 5];
export const WORKER_SECTIONS = ['disk', 'gpu', 'fan', 'processes'];

export function preferences(saved) {
    return {
        statusTheme: saved?.statusTheme === 'white' ? 'white' : 'dark',
        interval: INTERVALS.includes(saved?.interval) ? saved.interval : 1,
        visible: Object.fromEntries(Object.keys(SECTIONS).map(key => [key, saved?.visible?.[key] !== false])),
    };
}

export function samplingPlan(visible, panelDue, open) {
    return {
        cpu: panelDue || visible.cpu,
        memory: panelDue || (open && visible.memory),
        network: visible.network,
    };
}

export function memorySample(used, total) {
    if (!(total > 0 && used >= 0 && used <= total))
        return null;
    return {used, total, percent: Math.round(100 * used / total)};
}

export function formatMemory(memory) {
    const gib = bytes => (bytes / 1024 ** 3).toFixed(1);
    return memory ? `${gib(memory.used)} / ${gib(memory.total)} GiB` : '– / – GiB';
}

export function addPoint(history, time, point) {
    history.push({time, ...point});
    while (time - history[0].time > 60)
        history.shift();
}

// 未安排采样时保留上一次读数；采样失败则清空基线。
export function updateUsage(previous, history, visible, plan, {time, counters, memory, network}) {
    const cpu = plan.cpu ? cpuUsage(previous?.counters, counters) : previous?.cpu;
    const rates = network && networkRates(previous?.network, network, time - previous?.time);
    if (visible.cpu && plan.cpu && cpu)
        addPoint(history.cpu, time, cpu);
    if (visible.network && rates)
        addPoint(history.network, time, rates);
    return {
        time, cpu, network, rates,
        counters: plan.cpu ? counters : previous?.counters,
        memory: plan.memory ? memory : previous?.memory,
    };
}

export const PANEL = {
    width: 336, rows: 7, rowHeight: 36, rowGap: 2, columnGap: 6, cardGap: 7, settingHeight: 46,
};

export const COLORS = {
    up: '#ff856a', down: '#4ce2ef', memory: '#51e5a4', gpu: '#ff81bd',
    background: '#2e2f33', border: '#55565b', card: '#3a3b40', cardBorder: '#4b4c52',
    text: '#fafafa', muted: '#c4c6cc', icon: '#dcdee2', divider: '#47484d',
    control: '#404146', hover: '#53545a', active: '#405570', selected: '#c8e4ff',
    switchOn: '#4486c8', switchOff: '#61646c',
    fill: '#3a4c60', pid: '#b9bec6', link: '#83c5ff', warning: '#ff9d92',
};

export function processDisplay(row, sort, max) {
    const value = sort === 'rss' ? formatBytes(row.rss) :
        row.cpu == null ? '–%' : `${row.cpu.toFixed(1)}%`;
    const width = Math.round(PANEL.width * 0.52 * (row[sort] ?? 0) / (max || 1));
    return {value, width};
}

// 用归一化坐标描述图形，Cairo 和 AppKit 只负责按实际尺寸绘制。
export function chart(kind, samples) {
    const base = kind === 'network' ? 0.5 : 1;
    const lines = [];
    if (samples.length < 2)
        return {base, lines};

    const last = samples.at(-1);
    const x = kind === 'disk'
        ? i => 1 - (last.time - samples[i].time) / 60
        : i => i / (samples.length - 1);
    function trace(key, color, floor, opacity, direction = 1) {
        const max = Math.max(floor, ...samples.map(s => s[key]));
        const points = samples.map((s, i) => [x(i), base * (1 - direction * s[key] / max)]);
        lines.push({color, opacity, points});
        return max;
    }
    if (kind === 'cpu') {
        const max = trace('busy', '#60baff', 25, 0.94);
        trace('system', '#bda0ff', max, 0.97);
    } else if (kind === 'network') {
        trace('up', COLORS.up, 1024, 0.84);
        trace('down', COLORS.down, 1024, 0.84, -1);
    } else if (kind === 'disk') {
        trace('write', '#b993ff', 65536, 0.16);
        trace('read', '#ffb45b', 65536, 0.16);
    } else if (kind === 'fan') {
        trace('rpm', '#57e1d7', 1400, 0.06);
    }
    return {base, lines};
}
