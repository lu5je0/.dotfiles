// 与 shared/stats.js 一起加载到 JavaScriptCore，原生层只传入系统计数器。
const sections = Object.keys(SECTIONS);
const percent = value => `${value ?? '–'}%`;

function diskRates(before, after, seconds) {
    if (!before || !after || !(seconds > 0))
        return null;
    const ids = Object.keys(after).filter(id => before[id]);
    if (!ids.length)
        return null;
    const rate = key => ids.reduce((sum, id) =>
        sum + Math.max(0, (after[id][key] - before[id][key]) || 0), 0) / seconds;
    return {read: rate('Bytes (Read)'), write: rate('Bytes (Write)')};
}

function createModel(saved) {
    const prefs = preferences(saved);
    prefs.statusTheme = saved?.statusTheme === 'white' ? 'white' : 'dark';
    const {visible} = prefs;
    const history = {cpu: [], network: [], disk: [], fan: []};
    let sample = {};
    let devices, disk, processMap, detailTime;
    let rows = [];

    function resetDetails() {
        devices = disk = processMap = detailTime = null;
        rows = [];
        history.disk.length = 0;
    }

    function toggle(key) {
        visible[key] = !visible[key];
        if (history[key])
            history[key].length = 0;
        if (key === 'network')
            sample.network = sample.rates = null;
        if (WORKER_SECTIONS.includes(key))
            resetDetails();
    }

    function usage(raw, time, panelDue, open) {
        const plan = samplingPlan(visible, panelDue, open);
        sample = updateUsage(sample, history, visible, plan, {
            time, counters: raw.cpu,
            memory: raw.memory && memorySample(raw.memory.used, raw.memory.total),
            network: plan.network && new Map(Object.entries(raw.network ?? {})),
        });
        const {cpu, memory} = sample;
        if (panelDue)
            return {cpu: cpu?.busy, memory: memory?.percent,
                label: `CPU ${percent(cpu?.busy)}，内存 ${percent(memory?.percent)}`};
    }

    function details(sample, time) {
        const elapsed = time - detailTime;
        disk = diskRates(devices?.disks, sample.disks, elapsed);
        if (disk)
            addPoint(history.disk, time, disk);
        rows = sample.processes ?? [];
        for (const row of rows) {
            const previous = processMap?.get(row.pid);
            row.cpu = previous && previous.start === row.start && elapsed > 0
                ? Math.max(0, row.seconds - previous.seconds) * 100 / elapsed : null;
        }
        processMap = new Map(rows.map(row => [row.pid, row]));
        devices = sample;
        detailTime = time;
    }

    function processes(query, sort) {
        const top = topProcesses(rows, query, sort, PANEL.rows);
        return top.map(({name, pid, start, cpu, rss}) => ({
            name, pid, start, ...processDisplay({cpu, rss}, sort, top[0][sort]),
        }));
    }

    function cards() {
        const {cpu, memory, network, rates} = sample;
        const [temp, power, busy] = formatCpu(cpu?.busy);
        const [gpu, bytes, gpuTemp, gpuPower] = formatGpu({busy: devices?.gpu, vram: devices?.gpuMemory});
        const interfaces = new Set(Array.from(network || [], ([key, info]) => info.label || key));
        const data = {
            cpu: [busy, `${temp}  ·  ${power}`],
            memory: [percent(memory?.percent), formatMemory(memory), memory?.percent],
            network: [[...interfaces].join(' · ') || '未连接', `↑ ${formatRate(rates?.up ?? 0)}`],
            disk: [disk ? formatRate(disk.read + disk.write) : '– MB/s', `可用 ${formatBytes(devices?.free)}`],
            gpu: [gpu, `${bytes}  ·  ${gpuTemp}  ·  ${gpuPower}`, devices?.gpu],
            fan: ['– RPM', '未提供风扇读数'],
        };
        return sections.filter(key => visible[key] && key !== 'processes').map(key => {
            const [value, detail, meter] = data[key];
            return {key, title: SECTIONS[key], value, detail, meter: meter ?? 0,
                down: key === 'network' ? `↓ ${formatRate(rates?.down ?? 0)}` : '',
                color: COLORS[key], chart: history[key] && chart(key, history[key])};
        });
    }

    return {prefs, toggle, usage, details, resetDetails, processes, cards,
        panel: PANEL, colors: COLORS, count: () => rows.length,
        sectionKeys: sections, sections: SECTIONS, intervals: INTERVALS,
        plan: (panelDue, open) => samplingPlan(visible, panelDue, open),
        targets: (cpu, memory) => prefs.statusTheme === 'white'
            ? ringTargets(cpu, memory, '#007aff', '#00ad76') : ringTargets(cpu, memory),
        frame: ringFrame, width: RING_WIDTH};
}
