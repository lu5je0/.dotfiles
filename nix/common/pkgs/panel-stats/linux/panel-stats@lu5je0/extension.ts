import Cairo from 'cairo';
import type Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import St from 'gi://St';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';
import type {PopupMenu} from 'resource:///org/gnome/shell/ui/popupMenu.js';
import type {History, Reading, Ring, Theme, Usage} from '../../shared/types.ts';
import type {EnergySample} from './linux.ts';
import {canAnimate, Dashboard} from './dashboard.ts';

import {cpuBars, cpuCounters, cpuMHz, diskCounters, memoryUsage, networkCounters, packageWatts, ringSteps} from './linux.ts';
import {RING_WIDTH, ringFrame, ringTargets, samplingPlan, updateUsage} from '../../shared/stats.ts';

Gio._promisify(Gio.File.prototype, 'load_contents_async');
Gio._promisify(Gio.File.prototype, 'enumerate_children_async');

const INTERVAL_MS = 1000;
const TRANSITION_MS = 250;

async function read(path: string, cancellable: Gio.Cancellable) {
    const [bytes] = await Gio.File.new_for_path(path).load_contents_async(cancellable);
    return new TextDecoder().decode(bytes);
}

async function findSensor(root: string, pattern: RegExp, names: string[], cancellable: Gio.Cancellable) {
    const entries = await Gio.File.new_for_path(root).enumerate_children_async('standard::name',
        Gio.FileQueryInfoFlags.NOFOLLOW_SYMLINKS, GLib.PRIORITY_DEFAULT, cancellable);
    for await (const entry of entries) {
        const id = entry.get_name();
        if (!pattern.test(id))
            continue;
        const name = await read(`${root}/${id}/name`, cancellable).catch(() => '');
        if (names.includes(name.trim()))
            return `${root}/${id}`;
    }
    return null;
}

async function readNumber(path: string | null, cancellable: Gio.Cancellable) {
    if (!path)
        return null;
    const text = await read(path, cancellable).catch(() => '');
    const value = Number(text);
    return text.trim() && Number.isFinite(value) ? value : null;
}

async function cpuSensors(cancellable: Gio.Cancellable) {
    const [hwmon, rapl, atomCPUs] = await Promise.all([
        findSensor('/sys/class/hwmon', /^hwmon\d+$/, ['coretemp', 'k10temp', 'zenpower'], cancellable)
            .catch(() => null),
        findSensor('/sys/class/powercap', /^intel-rapl:\d+$/, ['package-0'], cancellable)
            .catch(() => null),
        read('/sys/devices/cpu_atom/cpus', cancellable).catch(() => ''),
    ]);
    return {
        atomCPUs, temperature: hwmon && `${hwmon}/temp1_input`,
        energy: rapl && `${rapl}/energy_uj`,
        range: rapl ? await readNumber(`${rapl}/max_energy_range_uj`, cancellable) : null,
    };
}

async function activeNetwork(dev: string, cancellable: Gio.Cancellable) {
    // 只累计已连接的物理网卡，避免 VPN、容器和网桥重复计算。
    const counters = networkCounters(dev, name =>
        GLib.file_test(`/sys/class/net/${name}/device`, GLib.FileTest.EXISTS));
    await Promise.all([...counters.keys()].map(async name => {
        const state = await read(`/sys/class/net/${name}/operstate`, cancellable)
            .catch(() => 'down');
        if (state.trim() === 'down')
            counters.delete(name);
    }));
    return counters;
}

function drawing(parent: Clutter.Actor, style: string,
    paint: (cr: Cairo.Context, width: number, height: number) => void) {
    const area = new St.DrawingArea({style});
    parent.add_child(area);
    area.connect('repaint', () => {
        const cr = area.get_context();
        try {
            paint(cr, ...area.get_surface_size());
        } finally {
            cr.$dispose();
        }
    });
    return area;
}

function setColor(cr: Cairo.Context, color: string) {
    const rgb = Number.parseInt(color.slice(1), 16);
    cr.setSourceRGB((rgb >> 16) / 255, ((rgb >> 8) & 255) / 255, (rgb & 255) / 255);
}

function drawRings(cr: Cairo.Context, width: number, height: number, rings: Ring[], statusTheme: Theme) {
    const scale = Math.min(width, height) / 16;
    cr.translate(width / 2, height / 2);
    cr.scale(scale, scale);
    cr.setLineWidth(RING_WIDTH);
    cr.setLineCap(Cairo.LineCap.ROUND);

    for (const {radius, sweep, color: [r, g, b]} of rings) {
        if (statusTheme === 'white')
            cr.setSourceRGBA(1, 1, 1, 0.48);
        else
            setColor(cr, '#4d555e');
        cr.arc(0, 0, radius, 0, 2 * Math.PI);
        cr.stroke();
        if (sweep <= 0)
            continue;

        const start = -Math.PI / 2;
        // 弧长趋近 0 时淡出圆头，避免最后一帧突然消失。
        cr.setSourceRGBA(r / 255, g / 255, b / 255, Math.min(1, sweep / 0.05));
        cr.arc(0, 0, radius, start, start + sweep);
        cr.stroke();
    }
}

type Sensors = {reading?: boolean; previous?: EnergySample | null};

export default class PanelStats extends Extension {
    private indicator?: Indicator;

    enable() {
        this.indicator = new Indicator(this.uuid);
    }

    disable() {
        this.indicator?.destroy();
        this.indicator = undefined;
    }
}

class Indicator {
    private _button: PanelMenu.Button;
    private _details: Dashboard;
    private _rings: St.DrawingArea;
    private _frame: Ring[];
    private _tick = 0;
    private _gpuPath?: Promise<string | null>;
    private _panelCpu: Reading;
    private _panelMemory: Reading;
    private _history: History = {cpu: [], network: []};
    private _sample?: Usage;
    private _stat = '';
    private _previousStat = '';
    private _sensors: Sensors | null = null;
    private _sensorPaths?: ReturnType<typeof cpuSensors>;
    private _cancellable = new Gio.Cancellable();
    private _reading = false;
    private _timer: number;
    private _animationId = 0;

    constructor(uuid: string) {
        const button = new PanelMenu.Button(0.16, '系统监控');
        this._button = button;
        button.add_style_class_name('panel-stats');
        const menu = button.menu as PopupMenu;
        this._details = new Dashboard(menu, this._history, key => {
            if (key === 'statusTheme') {
                this._updateRings(this._panelCpu, this._panelMemory, false);
                return;
            }
            if (key === 'network' && this._sample)
                this._sample.network = new Map();
            if (key === 'cpu' || key === 'network')
                this._history[key].length = 0;
        }, active => {
            // 从设置页返回或重新展开时重取能耗基线。
            this._sensors = active ? {} : null;
            if (this._sensors) {
                if (this._sample)
                    this._details.update(this._sample);
                this._refreshDetails(this._sensors);
            }
        });
        this._frame = ringTargets(0, 0, this._details.prefs.statusTheme);
        this._rings = drawing(button, 'width: 16px; height: 16px;', (cr, w, h) =>
            drawRings(cr, w, h, this._frame, this._details.prefs.statusTheme));
        menu.connect('open-state-changed', (_menu, open) => this._details.setOpen(open));
        Main.panel.addToStatusArea(uuid, button, 1, 'left');

        this._refresh(this._cancellable);
        this._timer = GLib.timeout_add(GLib.PRIORITY_DEFAULT, INTERVAL_MS, () => {
            this._refresh(this._cancellable);
            return GLib.SOURCE_CONTINUE;
        });
    }

    _stopAnimation() {
        if (this._animationId) {
            GLib.Source.remove(this._animationId);
            this._animationId = 0;
        }
    }

    _updateRings(cpu: Reading, memory: Reading, animate = true) {
        if (animate && cpu === this._panelCpu && memory === this._panelMemory)
            return;

        this._panelCpu = cpu;
        this._panelMemory = memory;
        this._button.accessible_name = `CPU ${cpu ?? '–'}%，内存 ${memory ?? '–'}%`;

        this._stopAnimation();
        const from = this._frame;
        const to = ringTargets(cpu, memory, this._details.prefs.statusTheme);
        if (!animate || !canAnimate(this._rings)) {
            this._frame = to;
            this._rings.queue_repaint();
            return;
        }

        const scale = St.ThemeContext.get_for_stage(global.stage).scale_factor;
        const frameMs = Math.ceil(TRANSITION_MS / ringSteps(from, to, scale));
        const start = GLib.get_monotonic_time();
        this._animationId = GLib.timeout_add(GLib.PRIORITY_DEFAULT, frameMs, () => {
            const elapsed = (GLib.get_monotonic_time() - start) / 1000;
            this._frame = ringFrame(from, to, elapsed / TRANSITION_MS);
            this._rings.queue_repaint();
            if (elapsed < TRANSITION_MS)
                return GLib.SOURCE_CONTINUE;

            this._animationId = 0;
            return GLib.SOURCE_REMOVE;
        });
    }

    async _refreshDetails(sensors: Sensors, readCpu = this._details.visible.cpu) {
        if (!readCpu) {
            if (this._sample)
                this._details.update(this._sample);
            return;
        }
        if (sensors.reading)
            return;
        sensors.reading = true;
        const cancellable = this._cancellable;
        this._sensorPaths ??= cpuSensors(cancellable);
        const paths = await this._sensorPaths;
        if (sensors !== this._sensors)
            return;

        const [temperature, info, current] = await Promise.all([
            readNumber(paths.temperature, cancellable),
            read('/proc/cpuinfo', cancellable).catch(() => ''),
            readNumber(paths.energy, cancellable).then(energy =>
                energy === null ? null : {energy, time: GLib.get_monotonic_time()}),
        ]);
        if (sensors !== this._sensors)
            return;

        const watts = packageWatts(sensors.previous, current, paths.range);
        sensors.previous = current;
        sensors.reading = false;
        if (this._sample)
            this._details.update(this._sample, temperature, watts, cpuMHz(info),
                cpuBars(this._previousStat, this._stat, info, paths.atomCPUs));
    }

    async _refresh(cancellable: Gio.Cancellable) {
        if (this._reading)
            return;
        this._reading = true;
        try {
            const previous = this._sample;
            const {visible} = this._details;
            const open = !!this._sensors;
            const plan = samplingPlan(visible, this._tick, open);
            this._tick = open ? 1 : this._tick + 1;
            if (plan.gpu)
                this._gpuPath ??= findSensor('/sys/class/hwmon', /^hwmon\d+$/, ['amdgpu'], cancellable)
                    .then(dir => dir && dir + '/device/gpu_busy_percent').catch(() => null);
            const [stat, meminfo, network, disk, gpu] = await Promise.all([
                read('/proc/stat', cancellable),
                read('/proc/meminfo', cancellable),
                plan.network ? read('/proc/net/dev', cancellable).then(dev => activeNetwork(dev, cancellable)) : null,
                plan.disk ? read('/proc/diskstats', cancellable).then(diskCounters).catch(() => undefined) : undefined,
                plan.gpu ? this._gpuPath!.then(path => readNumber(path, cancellable)) : null,
            ]);
            if (cancellable.is_cancelled())
                return;

            // 复用双环已读取的两帧，只在展开时解析各逻辑 CPU 的计数。
            this._previousStat = this._stat;
            this._stat = visible.cpu ? stat : '';
            this._sample = updateUsage(previous, this._history, visible, plan, {
                time: GLib.get_monotonic_time() / 1e6,
                counters: stat ? cpuCounters(stat) : null,
                memory: meminfo ? memoryUsage(meminfo) : null,
                network,
            });
            this._details.recordUsage(this._sample);
            if (plan.disk || plan.gpu)
                this._details.recordTotals(this._sample.time, visible.disk ? disk : undefined, visible.gpu ? gpu : null);
            if (previous)
                this._updateRings(this._sample.cpu?.busy, this._sample.memory?.percent);
            if (this._sensors) {
                this._refreshDetails(this._sensors);
                this._details.poll();
            }
        } catch (error) {
            if (!cancellable.is_cancelled())
                console.error(error);
        } finally {
            if (!cancellable.is_cancelled())
                this._reading = false;
        }
    }

    destroy() {
        if (this._timer)
            GLib.Source.remove(this._timer);
        this._stopAnimation();
        this._cancellable.cancel();
        this._sensors = null;
        this._details.setOpen(false);
        this._button.destroy();
    }
}
