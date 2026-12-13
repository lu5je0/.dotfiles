import {
    addPoint, cardKeys, chartReader, COLORS, formatBytes, formatCpu, formatGpu, formatMemory, formatRate,
    INTERVALS, memorySample, PANEL, preferences, processDisplay, RING_WIDTH, ringTargets,
    samplingPlan, sectionKeys, SECTIONS, topProcesses, updateUsage, WORKER_SECTIONS,
} from '../shared/stats.ts';
import type {
    Card, Charts, CpuCounters, DiskRates, NetworkCounters, Process, Reading, SavedPreferences, Section, Sort, Usage,
} from '../shared/types.ts';

type RawUsage = {
    cpu?: CpuCounters;
    memory?: {used: number; total: number};
    network?: Record<string, NetworkCounters>;
};
type Disks = Record<string, Record<string, number>>;
type ProcessCounter = Omit<Process, 'cpu'> & {seconds: number};
type Devices = {
    disks?: Disks;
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

function diskRates(before: Disks | undefined, after: Disks | undefined, seconds: number) {
    if (!before || !after || !(seconds > 0))
        return null;
    const ids = Object.keys(after).filter(id => before[id]);
    if (!ids.length)
        return null;
    const rate = (key: string) => ids.reduce((sum, id) =>
        sum + Math.max(0, (after[id][key] - before[id][key]) || 0), 0) / seconds;
    return {read: rate('Bytes (Read)'), write: rate('Bytes (Write)')};
}

function watts(before: Devices | null, after: Devices, key: 'cpuJoules' | 'gpuJoules') {
    if (before?.energyTime == null || after.energyTime == null)
        return null;
    const elapsed = after.energyTime - before.energyTime;
    const start = before[key], end = after[key];
    return start != null && end != null && end >= start && elapsed >= 0.1 ? (end - start) / elapsed : null;
}

export function createModel(saved?: SavedPreferences) {
    const prefs = preferences(saved);
    const {visible} = prefs;
    const history: Charts = {cpu: [], network: [], disk: [], fan: []};
    const plot = chartReader();
    let sample: Usage = {time: 0};
    let devices: Devices | null = null;
    let disk: DiskRates | null = null;
    let cpuPower: Reading = null, gpuPower: Reading = null, rpm: Reading = null;
    let processMap: Map<number, ProcessCounter> | null = null;
    let detailTime = 0;
    let rows: Process[] = [];

    function resetDetails() {
        devices = disk = processMap = null;
        detailTime = 0;
        rows = [];
        history.disk.length = history.fan.length = 0;
        cpuPower = gpuPower = rpm = null;
    }

    function toggle(key: Section) {
        visible[key] = !visible[key];
        if (key === 'cpu' || key === 'network' || key === 'disk' || key === 'fan')
            history[key].length = 0;
        if (key === 'network')
            sample.network = sample.rates = null;
        if (WORKER_SECTIONS.includes(key))
            resetDetails();
    }

    function usage(raw: RawUsage, time: number, panelDue: boolean, open: boolean) {
        const plan = samplingPlan(visible, panelDue, open);
        sample = updateUsage(sample, history, visible, plan, {
            time, counters: raw.cpu,
            memory: raw.memory && memorySample(raw.memory.used, raw.memory.total),
            network: plan.network ? new Map(Object.entries(raw.network ?? {})) : null,
        });
        const {cpu, memory} = sample;
        if (panelDue)
            return {cpu: cpu?.busy, memory: memory?.percent,
                label: `CPU ${percent(cpu?.busy)}，内存 ${percent(memory?.percent)}`};
    }

    function details(sample: Devices, time: number) {
        const elapsed = time - detailTime;
        disk = diskRates(devices?.disks, sample.disks, elapsed);
        if (disk)
            addPoint(history.disk, time, disk);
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
        devices = sample;
        detailTime = time;
    }

    function processes(query: string, sort: Sort) {
        const top = topProcesses(rows, query, sort, PANEL.rows);
        return top.map(({name, pid, start, cpu, rss}) => ({
            name, pid, start, ...processDisplay({cpu, rss}, sort, top[0][sort]),
        }));
    }

    function cards(update?: 'usage' | 'details') {
        const {cpu, memory, network, rates} = sample;
        const [busy, cpuDetail] = formatCpu(cpu?.busy, devices?.cpuTemperature, cpuPower, devices?.cpuMHz);
        const [gpu, bytes, gpuTemp, gpuWatts] = formatGpu({
            busy: devices?.gpu, vram: devices?.gpuMemory, temperature: devices?.gpuTemperature, watts: gpuPower,
        });
        const interfaces = new Set(Array.from(network || [], ([key, info]) => info.label || key));
        const data: Record<Card, [string, string, number?]> = {
            cpu: [busy, cpuDetail],
            memory: [percent(memory?.percent), formatMemory(memory), memory?.percent],
            network: [[...interfaces].join(' · ') || '未连接', `↑ ${formatRate(rates?.up ?? 0)}`],
            disk: [disk ? formatRate(disk.read + disk.write) : '– MB/s', `可用 ${formatBytes(devices?.free)}`],
            gpu: [gpu, `${bytes}  ·  ${gpuTemp}  ·  ${gpuWatts}`, devices?.gpu],
            fan: [`${rpm ?? '–'} RPM`, rpm == null ? '未提供风扇读数' :
                (devices?.fans?.length ?? 0) > 1 ? '多风扇最高转速' : '系统风扇'],
        };
        return cardKeys.filter(key => visible[key]).map(key => {
            const [value, detail, meter] = data[key];
            const card = {key, title: SECTIONS[key], value, detail, meter: meter ?? 0,
                down: key === 'network' ? `↓ ${formatRate(rates?.down ?? 0)}` : ''};
            if (key === 'memory' || key === 'gpu')
                return {...card, color: COLORS[key]};
            // 只跨 JavaScriptCore 传输本次采样更新的图表。
            const source = key === 'cpu' || key === 'network' ? 'usage' : 'details';
            return update && update !== source ? card : {...card, chart: plot(key, history[key])};
        });
    }

    return {prefs, toggle, usage, details, resetDetails, processes, cards,
        panel: PANEL, colors: COLORS, count: () => rows.length,
        sectionKeys, sections: SECTIONS, intervals: INTERVALS,
        plan: (panelDue: boolean, open: boolean) => samplingPlan(visible, panelDue, open),
        targets: (cpu: Reading, memory: Reading) => ringTargets(cpu, memory, prefs.statusTheme),
        width: RING_WIDTH};
}
