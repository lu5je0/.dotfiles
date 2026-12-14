import {COLORS, cpuUsage, formatBytes, formatGpu, formatMemory, formatRate, processDisplay, topProcesses} from './stats.ts';
import type {Plot} from './stats.ts';
import type {Card, CpuCounters, DiskRates, Gpu, History, Process, Reading, Usage, Visibility} from './types.ts';

export type Traffic = {name: string; pid: number; up: number; down: number};
export type Link = {
    name: string; wifi: boolean; ssid?: string; address?: string; gateway?: string;
    speed?: number; signal?: number; duplex?: string;
};
export type Extra = {
    cores?: CpuCounters[];
    cached?: number; swap?: number; wired?: number; compressed?: number; pressure?: number;
    links?: Link[];
    fans?: number[];
    total?: number;
};
export type IOProcess = Process & {read?: number; write?: number};
type Device = Extra & {gpu?: Gpu; rpm?: Reading; disk?: DiskRates | null; free?: number};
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

function graph(series: Point[], seconds: number, color: string, second?: string, fixed = 0): Plot {
    const time = series.at(-1)?.time ?? null;
    const base = second ? 0.5 : 1;
    const result: Plot = {base, time, lines: []};
    if (time == null)
        return result;
    const start = time - seconds;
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
    if (points.length < 2)
        return result;
    points.reverse();
    function trace(key: 'a' | 'b', tint: string) {
        const high = fixed || Math.max(1, ...points.map(p => p[key]));
        result.lines.push({color: tint, opacity: 0.16,
            points: points.map(p => [(p.time - start) / seconds, base * (1 + (key === 'a' ? -1 : 1) * p[key] / high)])});
    }
    trace('a', color);
    if (second)
        trace('b', second);
    return result;
}

export class Details {
    private history = new Map<Card | 'pressure', Point[]>();
    private usage: Usage = {time: 0};
    private device: Device = {};
    private cpuText = '';
    private processes: IOProcess[] = [];
    private cores: Reading[] = [];
    private rows: Row[] = [];
    private previous = new Map<number, IOProcess>();
    private last = 0;
    private message = '';
    private coreCounters?: CpuCounters[];
    key?: Card;
    connection = false;

    reset() {
        // 双环仍在更新，收起时只丢弃依赖面板采集的历史。
        for (const key of this.history.keys()) {
            if (key !== 'cpu' && key !== 'memory')
                this.history.delete(key);
        }
        this.cpuText = '';
        this.device = {};
        this.processes = [];
        this.select();
    }

    clearHistory(key: Card) {
        this.history.delete(key);
    }

    select(key?: Card, connection = key === 'network') {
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

    // 复用顶栏和面板的实际采样，跳过仅刷新网络的半秒时刻。
    recordUsage(sample: Usage, visible: Visibility, plan: {cpu: boolean; memory: boolean}) {
        this.usage = sample;
        if (visible.cpu && plan.cpu)
            this.append('cpu', sample.time, sample.cpu?.busy);
        if (visible.memory && plan.memory)
            this.append('memory', sample.time, sample.memory?.percent);
    }

    update(history: History, cpuText: string) {
        const sample = this.usage;
        this.cpuText = cpuText;
        if (!this.history.has('network')) {
            for (const point of history.network)
                this.append('network', point.time, point.up, point.down);
        } else if (sample.rates) {
            this.append('network', sample.time, sample.rates.up, sample.rates.down);
        }
    }

    devices(time: number, device: Device, processes: IOProcess[]) {
        this.device = device;
        this.processes = processes;
        this.append('fan', time, device.rpm);
        this.append('gpu', time, device.gpu?.busy);
        this.append('disk', time, device.disk?.write, device.disk?.read);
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
        this.rows = rows.map(({name, pid, up, down}) => ({name, pid, left: up, right: down}));
    }

    view(seconds = 60, query = '', column = 0, ascending = false, page = 0) {
        const key = this.key!;
        const {cpu, memory, network, rates} = this.usage;
        const d = this.device;
        const net = key === 'network';
        const disk = key === 'disk';
        const table = disk || (net && !this.connection);
        const tint = net ? COLORS.network : disk ? '#cab8ee' : COLORS[key];
        const other = net ? COLORS.down : disk ? COLORS.cpu : undefined;
        const series = this.history.get(key) ?? [];
        const chart = graph(series, seconds, tint, other, ['cpu', 'memory', 'gpu'].includes(key) ? 100 : 0);
        const info: Pair[] = [];
        let primary = '', secondary = '', note = '';
        let pressure: Plot | undefined;
        if (net) {
            primary = '↑ ' + rate(rates?.up);
            secondary = '↓ ' + rate(rates?.down);
            if (this.connection) {
                for (const link of d.links ?? []) {
                    const counters = network?.get(link.name);
                    info.push([link.wifi ? 'Wi-Fi' : '以太网', link.name],
                        [link.wifi ? '网络名称' : '双工模式', (link.wifi ? link.ssid : link.duplex) || '–'],
                        ['协商速率', linkSpeed(link.speed)], ['本机 IP', link.address || '–'], ['网关', link.gateway || '–']);
                    if (link.wifi)
                        info.push(['信号强度', link.signal ? link.signal + ' dBm' : '–']);
                    info.push(['网卡累计', '↑ ' + formatBytes(counters?.tx) + '    ↓ ' + formatBytes(counters?.rx)]);
                }
                if (!info.length)
                    note = d.links ? '没有活动的物理网卡' : '正在读取连接信息…';
            }
        } else if (disk) {
            primary = '写 ' + rate(d.disk?.write);
            secondary = '读 ' + rate(d.disk?.read);
            note = '可用空间   ' + formatBytes(d.free) + ' / ' + formatBytes(d.total);
        } else if (key === 'cpu') {
            primary = pct(cpu?.busy);
            secondary = '用户 ' + pct(cpu?.user) + '   系统 ' + pct(cpu?.system);
            note = this.cpuText;
        } else if (key === 'memory') {
            primary = pct(memory?.percent);
            secondary = formatMemory(memory);
            if (d.wired != null && d.compressed != null) {
                const level = d.pressure;
                info.push(['内存压力', level ? ['正常', '警告', '严重'][level - 1] : '–'],
                    ['应用内存', formatBytes(memory && Math.max(0, memory.used - d.wired - d.compressed))],
                    ['联动内存', formatBytes(d.wired)], ['已压缩', formatBytes(d.compressed)]);
                if (level)
                    pressure = graph(this.history.get('pressure') ?? [], seconds, pressureColors[level - 1], undefined, 3.2);
            } else {
                info.push(['可用内存', formatBytes(memory && memory.total - memory.used)]);
            }
            info.push(['文件缓存', formatBytes(d.cached)], ['已用交换空间', formatBytes(d.swap)]);
        } else if (key === 'gpu') {
            const [usage, bytes, temp, watts] = formatGpu(d.gpu ?? {});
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
        if (key === 'memory' || key === 'cpu') {
            const sort = key === 'cpu' ? 'cpu' : 'rss';
            if (this.processes.length)
                info.push([sort === 'cpu' ? 'CPU 占用最高的进程' : '内存占用最高的进程', '']);
            for (const row of topProcesses(this.processes, '', sort, 4))
                info.push([row.name + '  ·  ' + row.pid, processDisplay(row, sort, 1).value]);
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
        const pages = Math.max(1, Math.ceil(matches.length / 6));
        page = Math.min(pages - 1, Math.max(0, page));
        const rows = matches.slice(page * 6, page * 6 + 6).map(r =>
            [r.name, r.pid ? String(r.pid) : '–', rate(r.left), rate(r.right)]);
        const columns = (net ? ['上传', '下载'] : ['写入', '读取']).map((name, i) =>
            name + (column === i ? ascending ? ' ↑' : ' ↓' : ''));
        const status = this.message || (matches.length ? matches.length + ' 个进程' :
            term ? '没有匹配的进程' : net ? '暂无进程流量' : '正在读取进程…');
        return {chart, pressure, primary, secondary, tint, other: other ?? COLORS.muted, info, note, table,
            cores: key === 'cpu' ? this.cores.map(n => n ?? -1) : [], columns, rows, pages, page, status};
    }
}
