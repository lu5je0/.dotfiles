import {Details} from '../shared/details.ts';
import type {Extra, IOProcess, Traffic} from '../shared/details.ts';
import {
    addPoint, cardKeys, chartReader, COLORS, coreBars, cpuUsage, formatBytes, formatCpu, formatGpu, formatMemory, formatRate,
    memorySample, PANEL, preferences, processDisplay, processRowCount, RING_WIDTH, ringTargets,
    samplingPlan, sectionKeys, SECTIONS, updateUsage, WORKER_SECTIONS,
} from '../shared/stats.ts';
import type {
    Card, Charts, CpuCounters, DiskCounters, Memory, NetworkCounters, Reading, SavedPreferences, Section, Sort, Usage,
} from '../shared/types.ts';

type RawUsage = {
    cpu?: CpuCounters;
    memory?: Omit<Memory, 'percent'>;
    network?: Record<string, NetworkCounters>;
};
type ProcessCounter = Omit<IOProcess, 'cpu'> & {seconds: number};
type Devices = Extra & {
    cores?: CpuCounters[];
    coreTypes?: string[];
    traffic?: string;
    disks?: DiskCounters;
    processes?: ProcessCounter[];
    free?: number;
    gpu?: number;
    gpuMemory?: number;
    cpuTemperature?: number;
    cpuMHz?: number;
    gpuTemperature?: number;
    energyTime?: number;
    cpuJoules?: number;
    gpuJoules?: number;
    fans?: number[];
};

const percent = (value: Reading) => `${value ?? '–'}%`;

function watts(before: Devices | null, after: Devices, key: 'cpuJoules' | 'gpuJoules') {
    if (before?.energyTime == null || after.energyTime == null)
        return null;
    const elapsed = after.energyTime - before.energyTime;
    const start = before[key], end = after[key];
    return start != null && end != null && end >= start && elapsed >= 0.1 ? (end - start) / elapsed : null;
}

type NetworkProcess = {name: string; pid: number; rx: number; tx: number};

// nettop 的首列可带时间戳，进程名本身也可以包含点号、逗号和空格。
export function networkProcesses(csv: string) {
    const result = new Map<number, NetworkProcess>();
    for (const line of csv.split('\n')) {
        const row = line.trim().match(/^(?:[\d:.]+,|,)?(.+)\.(\d+),(\d+),(\d+),?$/);
        if (!row)
            continue;
        const pid = Number(row[2]);
        const old = result.get(pid);
        result.set(pid, {pid, name: row[1], rx: Number(row[3]) + (old?.rx ?? 0), tx: Number(row[4]) + (old?.tx ?? 0)});
    }
    return result;
}

export function createModel(saved?: SavedPreferences) {
    const prefs = preferences(saved);
    const {visible} = prefs;
    const page = new Details();
    const history: Charts = {cpu: [], network: [], disk: page.diskHistory, fan: []};
    const plot = chartReader();
    let sample: Usage = {time: 0};
    let devices: Devices | null = null;
    let cpuPower: Reading = null, gpuPower: Reading = null, rpm: Reading = null;
    // 收起后只保留用于显示的频率，重新采样时仍从新的计数器基线开始。
    let lastCpuMHz: Reading = null;
    let missedFrequencySamples = 0;
    let processMap: Map<number, ProcessCounter> | null = null;
    let detailTime = 0;
    let rows: IOProcess[] = [];
    let previousNet = new Map<number, NetworkProcess>();

    function select(key?: Card, connection?: boolean) {
        page.select(key, connection);
        previousNet.clear();
    }

    function resetDetails() {
        page.reset();
        if (lastCpuMHz != null)
            page.cpuText = formatCpu(undefined, undefined, undefined, lastCpuMHz).detail;
        previousNet.clear();
        devices = processMap = null;
        detailTime = 0;
        rows = [];
        history.fan.length = 0;
        cpuPower = gpuPower = rpm = null;
    }

    function toggle(key: Section) {
        visible[key] = !visible[key];
        if (key === 'cpu' && !visible.cpu) {
            page.cores = [];
            if (devices)
                devices = {...devices, cores: undefined};
            lastCpuMHz = null;
            page.cpuText = '';
        }
        if (key !== 'processes')
            page.clearHistory(key);
        if (key === 'cpu' || key === 'network' || key === 'fan')
            history[key].length = 0;
        if (key === 'network')
            sample.network = sample.rates = null;
        if (WORKER_SECTIONS.includes(key))
            resetDetails();
    }

    function usage(raw: RawUsage, time: number, tick: number, open: boolean) {
        const plan = samplingPlan(visible, tick, open);
        const ram = raw.memory && memorySample(raw.memory.used, raw.memory.total);
        sample = updateUsage(sample, history, visible, plan, {
            time, counters: raw.cpu,
            memory: ram && {...ram, breakdown: raw.memory?.breakdown},
            network: plan.network ? new Map(Object.entries(raw.network ?? {})) : null,
        });
        page.recordUsage(sample, visible);
        const {cpu, memory} = sample;
        return {cpu: cpu?.busy, memory: memory?.percent,
            label: `CPU ${percent(cpu?.busy)}，内存 ${percent(memory?.percent)}`};
    }

    function totals(sample: Pick<Devices, 'disks' | 'gpu'>, time: number) {
        page.recordTotals(time, sample.disks, sample.gpu);
    }

    function details(sample: Devices, time: number) {
        totals(sample, time);
        const elapsed = time - detailTime;
        if (visible.cpu && sample.cpuMHz != null && sample.cpuMHz > 0 && Number.isFinite(sample.cpuMHz)) {
            lastCpuMHz = sample.cpuMHz;
            missedFrequencySamples = 0;
        } else if (lastCpuMHz != null && ++missedFrequencySamples >= 3) {
            lastCpuMHz = null;
        }
        cpuPower = watts(devices, sample, 'cpuJoules');
        gpuPower = watts(devices, sample, 'gpuJoules');
        rpm = sample.fans?.length ? Math.max(...sample.fans) : null;
        if (rpm != null)
            addPoint(history.fan, time, {rpm});
        const counters = sample.processes ?? [];
        rows = counters.map(row => {
            const previous = processMap?.get(row.pid);
            const cpu = previous && previous.start === row.start && elapsed > 0
                ? Math.max(0, row.seconds - previous.seconds) * 100 / elapsed : null;
            return {...row, cpu};
        });
        processMap = new Map(counters.map(row => [row.pid, row]));
        if (page.key === 'network' && !page.connection) {
            const current = networkProcesses(sample.traffic ?? '');
            const traffic: Traffic[] = [];
            for (const {name, pid, rx, tx} of current.values()) {
                const old = previousNet.get(pid);
                if (!old || old.name !== name || elapsed <= 0 || rx < old.rx || tx < old.tx)
                    continue;
                if (rx > old.rx || tx > old.tx)
                    traffic.push({name, pid, up: (tx - old.tx) / elapsed, down: (rx - old.rx) / elapsed});
            }
            page.traffic(traffic, sample.traffic == null ? '无法读取 nettop 数据' : '');
            previousNet = current;
        }
        if (visible.cpu && sample.cores) {
            const before = devices?.cores?.length === sample.cores.length ? devices.cores : undefined;
            const loads = sample.cores.map((c, i) => [cpuUsage(before?.[i], c)?.busy]);
            const types = sample.coreTypes;
            if (types?.length === loads.length && types.every(t => t === 'P' || t === 'E')) {
                const fast = loads.filter((_, i) => types[i] === 'P');
                const efficient = loads.filter((_, i) => types[i] === 'E');
                page.cores = coreBars([...fast, ...efficient], fast.length);
            } else {
                page.cores = coreBars(loads);
            }
        } else {
            page.cores = [];
        }
        page.cpuText = formatCpu(undefined, sample.cpuTemperature, cpuPower, lastCpuMHz).detail;
        page.devices(time, {...sample, rpm, gpu: {vram: sample.gpuMemory,
            temperature: sample.gpuTemperature, watts: gpuPower}}, rows);
        devices = sample;
        detailTime = time;
    }

    function processes(query: string, preferred: Sort, limit?: number) {
        const {top, sort} = page.processList(rows, query, preferred, limit);
        return top.map(({name, pid, start, cpu, rss}) => ({
            name, pid, start, ...processDisplay({cpu, rss}, sort, top[0][sort]),
        }));
    }

    function cards(update?: 'usage' | 'details') {
        const {cpu, memory, network, rates} = sample;
        const {disk, gpuBusy} = page;
        const readings = formatCpu(cpu?.busy, devices?.cpuTemperature, cpuPower, lastCpuMHz);
        const [gpu, bytes, gpuTemp, gpuWatts] = formatGpu({
            busy: gpuBusy, vram: devices?.gpuMemory, temperature: devices?.gpuTemperature, watts: gpuPower,
        });
        const interfaces = new Set(Array.from(network || [], ([key, info]) => info.label || key));
        const data: Record<Card, [string, string, number?]> = {
            cpu: [readings.busy + ' · ' + readings.frequency, readings.power],
            memory: [percent(memory?.percent), formatMemory(memory), memory?.percent],
            network: [[...interfaces].join(' · ') || '未连接', `↑ ${formatRate(rates?.up ?? 0)}`],
            disk: [disk ? formatRate(disk.read + disk.write) : '– MB/s', `可用 ${formatBytes(devices?.free)}`],
            gpu: [gpu, gpuWatts, gpuBusy ?? undefined],
            fan: [`${rpm ?? '–'} RPM`, rpm == null ? '未提供风扇读数' :
                (devices?.fans?.length ?? 0) > 1 ? '多风扇最高转速' : '系统风扇'],
        };
        return cardKeys.filter(key => visible[key]).map(key => {
            const [value, detail, meter] = data[key];
            const card = {key, title: SECTIONS[key], value, detail, meter: meter ?? 0,
                leading: key === 'network' ? `↓ ${formatRate(rates?.down ?? 0)}` : key === 'cpu' ? readings.temperature : ''};
            if (key === 'cpu')
                return update === 'usage' ? card : {...card, cores: page.cores};
            if (key === 'gpu')
                return {...card, color: COLORS.gpu, leading: gpuTemp, center: bytes};
            if (key === 'memory')
                return {...card, color: COLORS[key]};
            // 只跨 JavaScriptCore 传输本次采样更新的图表。
            const source = key === 'network' ? 'usage' : 'details';
            return update && update !== source ? card : {...card, chart: plot(key, history[key])};
        });
    }

    return {prefs, toggle, usage, totals, details, resetDetails, processes, cards, select,
        view: (seconds: number, query: string, column: number, limit: number) =>
            page.view(seconds, query, column, limit),
        panel: PANEL, colors: COLORS, count: () => rows.length,
        processRowCount: (available: number) => processRowCount(available, page.key ? PANEL.detailRows : Infinity),
        sectionKeys, sections: SECTIONS,
        plan: (tick: number, open: boolean) => samplingPlan(visible, tick, open),
        targets: (cpu: Reading, memory: Reading) => ringTargets(cpu, memory, prefs.statusTheme),
        width: RING_WIDTH};
}
