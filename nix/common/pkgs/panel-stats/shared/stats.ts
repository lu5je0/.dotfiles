import type {
    Charts, CpuCounters, CpuUsage, Gpu, History, Memory, Network, Preferences, Process, Reading, Ring,
    Sample, SavedPreferences, Section, Sort, Theme, Timed, Usage, Visibility,
} from './types.ts';

export function cpuUsage(before?: CpuCounters | null, after?: CpuCounters | null): CpuUsage | null {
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

const ringStops = [
    {load: 0, dark: [60, 222, 134], white: [0, 157, 105]},
    {load: 30, dark: [98, 227, 104], white: [37, 185, 83]},
    {load: 60, dark: [255, 218, 85]},
    {load: 75, dark: [255, 152, 61]},
    {load: 90, dark: [255, 83, 78]},
];

function ringColor(percent: number, theme: Theme) {
    let from = ringStops[0];
    for (let i = 1; i < ringStops.length; i++) {
        const to = ringStops[i];
        if (percent <= to.load) {
            const t = (percent - from.load) / (to.load - from.load);
            const end = to[theme] ?? to.dark;
            return (from[theme] ?? from.dark).map((c, j) => Math.round(c + (end[j] - c) * t));
        }
        from = to;
    }
    return from.dark.slice();
}

export const RING_WIDTH = 2.2;
const RING_RADIUS = {cpu: 6.85, memory: 3.55};

export function ringTargets(cpu: Reading, memory: Reading, statusTheme: Theme = 'dark'): Ring[] {
    function target(radius: number, value: Reading) {
        const percent = Math.max(0, Math.min(100, value ?? 0));
        // 先算出端点再做插值，满载时也能平滑闭合圆头之间的缺口。
        const turn = 2 * Math.PI;
        const sweep = percent === 100 ? turn : (turn - RING_WIDTH / radius) * percent / 100;
        return {radius, sweep, color: ringColor(percent, statusTheme)};
    }

    return [target(RING_RADIUS.cpu, cpu), target(RING_RADIUS.memory, memory)];
}

export function ringFrame(from: Ring[], to: Ring[], progress: number) {
    if (progress >= 1)
        return to;

    const eased = 1 - (1 - progress) ** 2;
    const mix = (a: number, b: number) => a + (b - a) * eased;
    return to.map(({radius, sweep, color}, i) => ({
        radius,
        sweep: mix(from[i].sweep, sweep),
        color: color.map((channel, j) => mix(from[i].color[j], channel)),
    }));
}

export function networkRates(before: Network | null | undefined, after: Network, seconds: number) {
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

export function rateUnit(bytes: number) {
    if (bytes >= 1e9) return {scale: 1e9, unit: 'GB/s'};
    if (bytes >= 1e6) return {scale: 1e6, unit: 'MB/s'};
    if (bytes >= 1e3) return {scale: 1e3, unit: 'KB/s'};
    return {scale: 1, unit: 'B/s'};
}

// 网络和磁盘速率各用四个等宽区间，按每格的速率向上取整。
export function rateLimit(peak: number) {
    const step = Math.max(1, peak / 4);
    const power = 10 ** Math.floor(Math.log10(step));
    const rounded = [1, 1.5, 2, 2.5, 3, 4, 5, 6, 8].find(n => n * power >= step) ?? 10;
    return 4 * rounded * power;
}

export function formatRate(bytes: number) {
    const {scale, unit} = rateUnit(bytes);
    const value = bytes / scale;
    return `${value.toFixed(scale > 1 && value < 100 ? 1 : 0)} ${unit}`;
}

export function formatBytes(bytes: Reading) {
    if (bytes == null || !Number.isFinite(bytes))
        return '–';
    if (bytes >= 1024 ** 3)
        return `${(bytes / 1024 ** 3).toFixed(1)} GiB`;
    if (bytes >= 1024 ** 2)
        return `${Math.round(bytes / 1024 ** 2)} MiB`;
    return `${Math.round(bytes / 1024)} KiB`;
}

export type CoreBar = {x: number; width: number; busy: number; core: number; efficiency: boolean};

// 每个逻辑 CPU 单独绘制。同核线程之间留窄缝，不同线程数的核心组之间留宽缝。
export function coreBars(groups: Reading[][], efficiencyStart = groups.length): CoreBar[] {
    let x = 0;
    const bars: CoreBar[] = [];
    for (const [i, group] of groups.entries()) {
        if (i)
            x += i === efficiencyStart ? 7 : group.length > 1 ? 3 : 2;
        for (const [j, value] of group.entries()) {
            if (j)
                x += 1;
            bars.push({x, width: 4, busy: value ?? 0, core: i, efficiency: i >= efficiencyStart});
            x += 4;
        }
    }
    return bars.map(bar => ({...bar, x: bar.x / x, width: bar.width / x}));
}

export function formatCpu(busy?: Reading, temperature?: Reading, watts?: Reading, mhz?: Reading) {
    const temp = temperature != null && Number.isFinite(temperature) ? Math.round(temperature / 1000) : '–';
    const power = watts != null && Number.isFinite(watts) ? watts.toFixed(1) : '–';
    const frequency = mhz != null && mhz > 0 && Number.isFinite(mhz) ? (mhz / 1000).toFixed(2) : '–';
    return {busy: `${busy ?? '–'}%`, temperature: `${temp} °C`, frequency: `${frequency} GHz`, power: `${power} W`,
        detail: `${temp} °C · ${frequency} GHz · ${power} W`};
}

export function formatGpu(gpu: Gpu) {
    const {busy, vram, temperature, watts} = gpu;
    return [
        `${busy ?? '–'}%`,
        Number.isFinite(vram) ? formatBytes(vram) : '– GiB',
        `${temperature != null && Number.isFinite(temperature) ? Math.round(temperature / 1000) : '–'} °C`,
        `${watts != null && Number.isFinite(watts) ? Number(watts.toFixed(watts < 10 ? 1 : 0)) : '–'} W`,
    ];
}

export function topProcesses<T extends Process>(rows: T[], query: string, sort: Sort, count: number) {
    const term = query.trim().toLowerCase();
    return rows.filter(row => !term || String(row.pid).includes(term) ||
        row.name.toLowerCase().includes(term) || row.title?.toLowerCase().includes(term))
        .sort((a, b) => (b[sort] ?? -1) - (a[sort] ?? -1) || b.rss - a.rss || a.pid - b.pid)
        .slice(0, count);
}

export const SECTIONS = {
    cpu: 'CPU', memory: '内存', network: '网络', disk: '磁盘', gpu: 'GPU', fan: '风扇', processes: '进程',
};
export const sectionKeys = Object.keys(SECTIONS) as Section[];
export const cardKeys = sectionKeys.filter(key => key !== 'processes');
export const WORKER_SECTIONS: Section[] = ['disk', 'gpu', 'fan', 'processes'];

export function preferences(saved?: SavedPreferences): Preferences {
    return {
        statusTheme: saved?.statusTheme === 'white' ? 'white' : 'dark',
        visible: Object.fromEntries(sectionKeys.map(key => [key, saved?.visible?.[key] !== false])) as Visibility,
    };
}

// 双环每秒更新。其余总量收起后每五秒读取一次，详情采集器只在展开时运行。
export function samplingPlan(visible: Visibility, tick: number, open: boolean) {
    const due = open || tick % 5 === 0;
    return {network: due && visible.network, gpu: due && visible.gpu, disk: due && visible.disk};
}

export function memorySample(used: number, total: number) {
    if (!(total > 0 && used >= 0 && used <= total))
        return null;
    return {used, total, percent: Math.round(100 * used / total)};
}

export function formatMemory(memory?: Memory | null) {
    const gib = (bytes: number) => (bytes / 1024 ** 3).toFixed(1);
    return memory ? `${gib(memory.used)} / ${gib(memory.total)} GiB` : '– / – GiB';
}

const chartSeconds = 60;

export function addPoint<T>(history: Timed<T>[], time: number, point: T, keepEdge = false, seconds = chartSeconds) {
    history.push({time, ...point});
    const start = time - seconds;
    while (history[0].time < start) {
        // 固定时间轴需要左边界外的一个点来裁剪线段。整窗没有旧数据时重新起画。
        if (keepEdge && history.length > 2 && history[1].time > start)
            break;
        history.shift();
    }
}

export function updateUsage(previous: Usage | undefined, history: History, visible: Visibility,
    plan: ReturnType<typeof samplingPlan>, {time, counters, memory, network}: Sample): Usage {
    const cpu = cpuUsage(previous?.counters, counters);
    if (visible.cpu && cpu)
        addPoint(history.cpu, time, cpu);

    // 跳过网卡读取的几个时刻不能推进流量基线。
    const rates = plan.network
        ? network && networkRates(previous?.network, network, time - (previous?.networkTime ?? time))
        : previous?.rates;
    if (plan.network && rates)
        addPoint(history.network, time, rates);
    return {
        time, cpu, counters, memory, rates,
        network: plan.network ? network : previous?.network,
        networkTime: plan.network ? time : previous?.networkTime,
    };
}

export const PANEL = {
    transitionMs: 360, width: 344, height: 646, rows: 7, detailRows: 8, rowHeight: 30, rowGap: 1, processBarWidth: 54,
    cardHeight: 78, columnGap: 8, cardGap: 8, settingHeight: 46,
};

export function processRowCount(available: number, limit: number) {
    const {rowHeight, rowGap} = PANEL;
    const rows = Math.floor((available + rowGap) / (rowHeight + rowGap));
    return Math.max(1, Math.min(limit, rows));
}

export const COLORS = {
    background: '#282b30', card: '#32353a', cpuCard: '#313b49', memoryCard: '#303c3c',
    cpu: '#91bffa', memory: '#84d0b7', network: '#8cb9ff', down: '#7fd9b6',
    disk: '#cab8ee', gpu: '#9eb7d8', fan: '#91c4bd', processes: '#99c3ee',
    text: '#f1f3f5', muted: '#b7bdc6',
    pid: '#9da5b1', link: '#99c3ee', warning: '#ff9d92',
    switchOn: '#4486c8', switchOff: '#61646c',
};

export function processDisplay(row: Pick<Process, Sort>, sort: Sort, max: Reading) {
    const value = sort === 'rss' ? formatBytes(row.rss) :
        row.cpu == null ? '–%' : `${row.cpu.toFixed(1)}%`;
    const width = Math.round(PANEL.processBarWidth * (row[sort] ?? 0) / (max || 1));
    return {value, width};
}

// 用归一化坐标描述图形，Cairo 和 AppKit 只负责按实际尺寸绘制。
export function chart<K extends keyof Charts>(kind: K, samples: Charts[K]) {
    const base = 1;
    const lines: {color: string; opacity: number; points: number[][]}[] = [];
    if (samples.length < 2)
        return {base, lines};

    let data: Record<string, number>[] = samples;
    const last = data[data.length - 1];
    const start = last.time - chartSeconds;
    if (kind === 'disk' && data[0].time < start) {
        // 在计算量程前裁剪读写曲线，窗外的峰值不参与缩放。
        const [a, b] = data;
        const t = (start - a.time) / (b.time - a.time);
        data = [{time: start, read: a.read + (b.read - a.read) * t,
            write: a.write + (b.write - a.write) * t}, ...data.slice(1)];
    }
    const span = last.time - data[0].time;
    const x = (i: number) => {
        if (kind === 'disk')
            return (data[i].time - start) / chartSeconds;
        if (kind === 'network' && span > 0)
            return (data[i].time - data[0].time) / span;
        return i / (data.length - 1);
    };
    const peak = (key: string, floor: number) => Math.max(floor, ...data.map(s => s[key]));
    function trace(key: string, color: string, max: number, opacity: number) {
        const points = data.map((s, i) => [x(i), 1 - s[key] / max]);
        lines.push({color, opacity, points});
    }
    if (kind === 'cpu') {
        const max = peak('busy', 25);
        trace('busy', COLORS.cpu, max, 0.11);
        trace('system', '#8296b4', max, 0.11);
    } else if (kind === 'network') {
        const max = rateLimit(Math.max(...data.map(s => Math.max(s.down, s.up))));
        trace('down', COLORS.down, max, 0.17);
        trace('up', COLORS.network, max, 0.14);
    } else if (kind === 'disk') {
        const max = rateLimit(Math.max(...data.map(s => Math.max(s.write, s.read))));
        trace('write', COLORS.disk, max, 0.17);
        trace('read', COLORS.cpu, max, 0.14);
    } else if (kind === 'fan') {
        trace('rpm', COLORS.fan, peak('rpm', 1400), 0.09);
    }
    return {base, lines};
}

export type Plot = {
    time: number | null;
    base: number;
    lines: {color: string; opacity: number; points: number[][]; from?: number[][]}[];
};

// 按采样时间对齐两帧。过期点收拢到左端，新增点从上一帧的右端展开。
export function chartReader() {
    const last = new Map<keyof Charts, {graph: ReturnType<typeof chart>; plot: Plot}>();
    return function read<K extends keyof Charts>(kind: K, samples: Charts[K]): Plot {
        const previous = last.get(kind);
        const time = samples.at(-1)?.time ?? null;
        if (previous && previous.plot.time === time)
            return previous.plot;

        const graph = chart(kind, samples);
        const plot: Plot = {...graph, time};
        const overlap = samples.findIndex(s => s.time === previous?.plot.time) + 1;
        if (previous && overlap > 0) {
            plot.lines = graph.lines.map((line, i) => {
                const old = previous.graph.lines[i]?.points;
                if (!old)
                    return {...line, from: line.points.map(([x]) => [x, graph.base])};
                const added = samples.length - overlap;
                const dropped = old.length - overlap;
                if (dropped < 0)
                    return line;
                return {...line,
                    from: old.concat(Array<number[]>(added).fill(old[old.length - 1])),
                    points: Array<number[]>(dropped).fill(line.points[0]).concat(line.points),
                };
            });
        }
        last.set(kind, {graph, plot});
        return plot;
    };
}
