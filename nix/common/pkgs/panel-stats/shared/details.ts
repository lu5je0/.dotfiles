import {
    addPoint, COLORS, cpuUsage, formatBytes, formatGpu, formatMemory, formatRate, networkLimit, PANEL, rateUnit, topProcesses,
} from './stats.ts';
import type {Plot} from './stats.ts';
import type {Card, Charts, CpuCounters, DiskCounters, DiskRates, Gpu, Process, Reading, Sort, Usage, Visibility} from './types.ts';

export type Traffic = {name: string; pid: number; up: number; down: number};
export type Link = {
    name: string; wifi: boolean; ssid?: string; address?: string; gateway?: string;
    speed?: number; signal?: number; duplex?: string;
};
export type Extra = {
    cores?: CpuCounters[];
    cpuName?: string; cpuVolts?: Reading;
    memoryType?: string; memoryMTs?: number; memoryMHz?: number;
    cached?: number; swap?: number; pressure?: number;
    links?: Link[];
    fans?: number[];
    total?: number;
};
export type IOProcess = Process & {read?: number; write?: number};
type Device = Extra & {gpu?: Gpu; rpm?: Reading; free?: number};
type Point = {time: number; a: number; b: number};
type Row = {name: string; pid: number; left?: number; right?: number};
type Pair = [string, string];

export const ranges = [60, 300, 3600];
const pct = (n: Reading) => n == null ? '–' : n + '%';
const rate = (n: Reading) => n == null ? '–' : formatRate(n);
const pressureColors = [COLORS.memory, '#ffda55', COLORS.warning];

export function linkSpeed(speed?: number) {
    if (!speed || speed <= 0)
        return '–';
    return speed >= 1000 && speed % 100 === 0 ? speed / 1000 + ' Gbps' : speed + ' Mbps';
}

type Limits = Partial<Record<'a' | 'b', {high: number; seconds: number; until: number}>>;

function rateLimit(peak: number) {
    const power = 10 ** Math.floor(Math.log10(peak));
    const step = [1, 2, 2.5, 5].find(n => n * power >= peak) ?? 10;
    return step * power;
}

function graph(series: Point[], seconds: number, kind: Card | 'pressure', color: string, second?: string, limits: Limits = {}) {
    const time = series.at(-1)?.time ?? null;
    const split = kind === 'disk';
    const base = split ? 0.5 : 1;
    const start = (time ?? 0) - seconds;
    const points: Point[] = [];
    for (let i = series.length - 1; i >= 0 && series[i].time >= start; i--) {
        const prev = points.at(-1);
        const sample = series[i];
        // 同一像素保留峰值，避免长窗口漏掉短时压力和流量尖峰。
        if (prev && prev.time - sample.time < seconds / 360) {
            points[points.length - 1] = {time: prev.time, a: Math.max(prev.a, sample.a), b: Math.max(prev.b, sample.b)};
            continue;
        }
        points.push(sample);
    }
    points.reverse();
    function limit(key: 'a' | 'b') {
        if (kind === 'pressure')
            return 3.2;
        if (!second && kind !== 'fan')
            return 100;
        const peak = Math.max(1, ...points.map(p => kind === 'network' ? Math.max(p.a, p.b) : p[key]));
        const high = kind === 'network' ? networkLimit(peak) : split ? rateLimit(peak) : Math.ceil(peak / 400) * 400;
        // 扩大量程立即生效。缩小时按采样时间保留五秒，切换时间范围直接重算。
        if (time == null)
            return high;
        const old = limits[key];
        if (old && old.seconds === seconds && high < old.high && time < old.until)
            return old.high;
        limits[key] = {high, seconds, until: time + 5};
        return high;
    }
    const ticks: {text: string; color: string}[] = [];
    const lines: Plot['lines'] = [];
    const high = limit('a');
    const lower = split ? limit('b') : high;
    function rateTick(max: number, fraction: number, tint: string) {
        const {scale, unit} = rateUnit(max);
        return {text: max * fraction / scale + ' ' + unit, color: tint};
    }
    if (split && second) {
        ticks.push(rateTick(high, 1, color), rateTick(high, 0.5, color), {text: '0', color: COLORS.muted},
            rateTick(lower, 0.5, second), rateTick(lower, 1, second));
    } else if (kind !== 'pressure') {
        for (let i = 4; i >= 0; i--)
            ticks.push(kind === 'network' ? rateTick(high, i / 4, COLORS.muted) :
                {text: high * i / 4 + (kind === 'fan' ? '' : '%'), color: COLORS.muted});
    }
    function trace(key: 'a' | 'b', tint: string, max: number) {
        if (points.length < 2)
            return;
        const direction = split && key === 'b' ? 1 : -1;
        lines.push({color: tint, opacity: 0.16,
            points: points.map(p => [(p.time - start) / seconds, base * (1 + direction * p[key] / max)])});
    }
    trace('a', color, high);
    if (second)
        trace('b', second, lower);
    return {base, time, lines, ticks, inset: second ? 62 : 38};
}

export class Details {
    private history = new Map<Card | 'pressure', Point[]>();
    private limits: Limits = {};
    private usage: Usage = {time: 0};
    private device: Device = {};
    cpuText = '';
    private cores: Reading[] = [];
    private rows: Row[] = [];
    private previous = new Map<number, IOProcess>();
    private last = 0;
    private message = '';
    private coreCounters?: CpuCounters[];
    private baseline?: {time: number; disks: DiskCounters};
    readonly diskHistory: Charts['disk'] = [];
    disk: DiskRates | null = null;
    gpuBusy: Reading;
    key?: Card;
    connection = false;

    reset() {
        this.history.delete('fan');
        this.cpuText = '';
        this.device = {};
        this.select();
    }

    clearHistory(key: Card) {
        this.history.delete(key);
        if (key === this.key)
            this.limits = {};
        if (key === 'disk') {
            this.baseline = undefined;
            this.disk = null;
            this.diskHistory.length = 0;
        } else if (key === 'gpu') {
            this.gpuBusy = null;
        }
    }

    select(key?: Card, connection = key === 'network') {
        if (key !== this.key)
            this.limits = {};
        this.key = key;
        this.connection = connection;
        this.rows = [];
        this.previous.clear();
        this.cores = [];
        this.coreCounters = undefined;
        this.last = 0;
        this.message = '';
        this.device.links = undefined;
        this.device.pressure = undefined;
        this.history.delete('pressure');
    }

    processList<T extends Process>(rows: T[], query: string, preferred: Sort) {
        const fixed = this.key === 'cpu' ? 'cpu' : this.key === 'memory' ? 'rss' : undefined;
        const sort = fixed ?? preferred;
        const top = topProcesses(rows, fixed ? '' : query, sort, fixed ? PANEL.detailRows : PANEL.rows);
        return {top, sort};
    }

    private append(key: Card | 'pressure', time: number, a: Reading, b = 0) {
        if (a == null)
            return;
        const series = this.history.get(key) ?? [];
        if (time <= (series.at(-1)?.time ?? -Infinity))
            return;
        series.push({time, a, b});
        while (time - series[0].time > 3600)
            series.shift();
        this.history.set(key, series);
    }

    recordUsage(sample: Usage, visible: Visibility) {
        this.usage = sample;
        if (visible.cpu)
            this.append('cpu', sample.time, sample.cpu?.busy);
        if (visible.memory)
            this.append('memory', sample.time, sample.memory?.percent);
        if (visible.network && sample.networkTime === sample.time && sample.rates)
            this.append('network', sample.time, sample.rates.down, sample.rates.up);
    }

    recordTotals(time: number, disks: DiskCounters | undefined, gpuBusy: Reading) {
        this.gpuBusy = gpuBusy;
        this.append('gpu', time, gpuBusy);
        const previous = this.baseline;
        // 打开面板或切换页面可能紧跟一次定时采样，过短的差分会放大读写速率。
        if (previous && time - previous.time < 0.1)
            return;
        this.baseline = disks && {time, disks};
        this.disk = null;
        if (!disks || !previous)
            return;
        const ids = Object.keys(disks).filter(id => previous.disks[id]);
        if (!ids.length)
            return;
        const elapsed = time - previous.time;
        const speed = (key: 'read' | 'write') => ids.reduce((sum, id) =>
            sum + Math.max(0, disks[id][key] - previous.disks[id][key]), 0) / elapsed;
        this.disk = {read: speed('read'), write: speed('write')};
        addPoint(this.diskHistory, time, this.disk);
        this.append('disk', time, this.disk.write, this.disk.read);
    }

    devices(time: number, device: Device, processes: IOProcess[]) {
        this.device = device;
        this.append('fan', time, device.rpm);
        if (this.key === 'memory')
            this.append('pressure', time, device.pressure);
        if (this.key === 'cpu') {
            this.cores = device.cores?.map((c, i) => cpuUsage(this.coreCounters?.[i], c)?.busy) ?? [];
            this.coreCounters = device.cores;
        }
        if (this.key !== 'disk')
            return;
        const dt = time - this.last;
        this.rows = processes.map(row => {
            const old = this.previous.get(row.pid);
            const delta = (key: 'read' | 'write') => {
                const a = old?.[key], b = row[key];
                if (old?.start === row.start && a != null && b != null && b >= a && dt > 0)
                    return (b - a) / dt;
            };
            return {name: row.name, pid: row.pid, left: delta('write'), right: delta('read')};
        });
        this.previous = new Map(processes.map(r => [r.pid, r]));
        this.last = time;
    }

    traffic(rows: Traffic[], message = '') {
        this.message = message;
        this.rows = rows.map(({name, pid, up, down}) => ({name, pid, left: down, right: up}));
    }

    view(seconds = 60, query = '', column = 0, ascending = false, limit = PANEL.rows) {
        const key = this.key!;
        const {cpu, memory, network, rates} = this.usage;
        const d = this.device;
        const net = key === 'network';
        const disk = key === 'disk';
        const table = disk || (net && !this.connection);
        const tint = net ? COLORS.down : disk ? '#cab8ee' : COLORS[key];
        const other = net ? COLORS.network : disk ? COLORS.cpu : undefined;
        const series = this.history.get(key) ?? [];
        const chart = graph(series, seconds, key, tint, other, this.limits);
        const info: Pair[] = [];
        let primary = '', secondary = '', note = '';
        let pressure: Plot | undefined;
        if (net) {
            primary = '↓ ' + rate(rates?.down);
            secondary = '↑ ' + rate(rates?.up);
            if (this.connection) {
                for (const link of d.links ?? []) {
                    const counters = network?.get(link.name);
                    info.push([link.wifi ? 'Wi-Fi' : '以太网', link.name],
                        [link.wifi ? '网络名称' : '双工模式', (link.wifi ? link.ssid : link.duplex) || '–'],
                        ['协商速率', linkSpeed(link.speed)], ['本机 IP', link.address || '–'], ['网关', link.gateway || '–']);
                    if (link.wifi)
                        info.push(['信号强度', link.signal ? link.signal + ' dBm' : '–']);
                    info.push(['网卡累计', '↓ ' + formatBytes(counters?.rx) + '    ↑ ' + formatBytes(counters?.tx)]);
                }
                if (!info.length)
                    note = d.links ? '没有活动的物理网卡' : '正在读取连接信息…';
            }
        } else if (disk) {
            primary = '写 ' + rate(this.disk?.write);
            secondary = '读 ' + rate(this.disk?.read);
            note = '可用空间   ' + formatBytes(d.free) + ' / ' + formatBytes(d.total);
        } else if (key === 'cpu') {
            primary = pct(cpu?.busy);
            secondary = '用户 ' + pct(cpu?.user) + '   系统 ' + pct(cpu?.system);
            const volts = d.cpuVolts;
            const voltage = volts != null && volts > 0 && volts < 3 ? volts.toFixed(2) + ' V' : '';
            note = [this.cpuText, voltage].filter(Boolean).join(' · ');
        } else if (key === 'memory') {
            primary = pct(memory?.percent);
            secondary = formatMemory(memory);
            const speed = d.memoryMTs;
            const spec = d.memoryType ? [d.memoryType] : [];
            const mhz = d.memoryMHz ?? (speed && d.memoryType?.includes('DDR') ? speed / 2 : undefined);
            if (mhz && mhz > 0 && Number.isFinite(mhz))
                spec.push(mhz + ' MHz');
            if (speed && speed > 0 && Number.isFinite(speed))
                spec.push(speed + ' MT/s');
            note = spec.join(' · ');
            if (memory?.breakdown) {
                const {wired, compressed} = memory.breakdown;
                const level = d.pressure;
                info.push(['内存压力', level ? ['正常', '警告', '严重'][level - 1] : '–'],
                    ['应用内存', formatBytes(Math.max(0, memory.used - wired - compressed))],
                    ['联动内存', formatBytes(wired)], ['已压缩', formatBytes(compressed)]);
                if (level)
                    pressure = graph(this.history.get('pressure') ?? [], seconds, 'pressure', pressureColors[level - 1]);
            } else {
                info.push(['可用内存', formatBytes(memory && memory.total - memory.used)]);
            }
            info.push(['文件缓存', formatBytes(memory?.breakdown?.cached ?? d.cached)], ['已用交换空间', formatBytes(d.swap)]);
        } else if (key === 'gpu') {
            const [usage, bytes, temp, watts] = formatGpu({...d.gpu, busy: this.gpuBusy});
            primary = usage;
            info.push(['图形内存', bytes], ['温度', temp], ['功耗', watts]);
        } else {
            primary = (d.rpm ?? '–') + ' RPM';
            d.fans?.forEach((rpm, i) => info.push(['风扇 ' + (i + 1), rpm + ' RPM']));
            if (!info.length)
                note = '未提供风扇读数';
        }
        if ((key === 'fan' || key === 'gpu') && series.length) {
            const values = series.filter(p => p.time >= series[series.length - 1].time - seconds).map(p => p.a);
            const unit = key === 'gpu' ? '%' : ' RPM';
            info.push(['最低', Math.min(...values) + unit], ['最高', Math.max(...values) + unit]);
        }
        const field = column ? 'right' : 'left';
        const term = query.trim().toLowerCase();
        const matches = table ? this.rows.filter(r => !term || r.name.toLowerCase().includes(term) || String(r.pid).includes(term))
            .sort((a, b) => {
                const x = a[field], y = b[field];
                if (x == null || y == null)
                    return Number(x == null) - Number(y == null);
                return (ascending ? x - y : y - x) || a.pid - b.pid;
            }) : [];
        const rows = matches.slice(0, limit).map(r =>
            [r.name, r.pid ? String(r.pid) : '–', rate(r.left), rate(r.right)]);
        const columns = (net ? ['下载', '上传'] : ['写入', '读取']).map((name, i) =>
            name + (column === i ? ascending ? ' ↑' : ' ↓' : ''));
        const count = matches.length > limit ? '前 ' + limit + ' / ' + matches.length : String(matches.length);
        const status = this.message || (matches.length ? count + ' 个进程' :
            term ? '没有匹配的进程' : net ? '暂无进程流量' : '正在读取进程…');
        return {chart, pressure, primary, secondary, tint, other: other ?? COLORS.muted, info, note, table,
            cpuName: key === 'cpu' ? d.cpuName ?? '' : '',
            cores: key === 'cpu' ? this.cores.map(n => n ?? -1) : [], columns, rows, status};
    }
}
