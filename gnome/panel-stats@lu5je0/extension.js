import Cairo from 'cairo';
import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import St from 'gi://St';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';
import {Dashboard} from './dashboard.js';

import {
    cpuCounters, cpuUsage, memoryUsage, networkCounters, networkRates,
    packageWatts, RING_WIDTH, ringFrame, ringTargets, samplingPlan,
} from './stats.js';

Gio._promisify(Gio.File.prototype, 'load_contents_async');
Gio._promisify(Gio.File.prototype, 'enumerate_children_async');

const INTERVAL_MS = 500;
const PANEL_INTERVAL_MS = 1000;
const TRANSITION_MS = 250;
const FRAME_MS = 32;
const HISTORY = 60000 / INTERVAL_MS;
async function read(path, cancellable) {
    const [bytes] = await Gio.File.new_for_path(path).load_contents_async(cancellable);
    return new TextDecoder().decode(bytes);
}

async function findSensor(root, pattern, names, cancellable) {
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

async function readNumber(path, cancellable) {
    if (!path)
        return null;
    const text = await read(path, cancellable).catch(() => '');
    const value = Number(text);
    return text.trim() && Number.isFinite(value) ? value : null;
}

async function cpuSensors(cancellable) {
    const [hwmon, rapl] = await Promise.all([
        findSensor('/sys/class/hwmon', /^hwmon\d+$/, ['coretemp', 'k10temp', 'zenpower'], cancellable)
            .catch(() => null),
        findSensor('/sys/class/powercap', /^intel-rapl:\d+$/, ['package-0'], cancellable)
            .catch(() => null),
    ]);
    return {
        temperature: hwmon && `${hwmon}/temp1_input`,
        energy: rapl && `${rapl}/energy_uj`,
        range: rapl && await readNumber(`${rapl}/max_energy_range_uj`, cancellable),
    };
}

async function activeNetwork(dev, cancellable) {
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

function drawing(parent, style, paint) {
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

function setColor(cr, color) {
    const rgb = Number.parseInt(color.slice(1), 16);
    cr.setSourceRGB((rgb >> 16) / 255, ((rgb >> 8) & 255) / 255, (rgb & 255) / 255);
}

function drawRings(cr, width, height, rings) {
    const scale = Math.min(width, height) / 16;
    cr.translate(width / 2, height / 2);
    cr.scale(scale, scale);
    cr.setLineWidth(RING_WIDTH);
    cr.setLineCap(Cairo.LineCap.ROUND);

    for (const {radius, sweep, color: [r, g, b]} of rings) {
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

export default class PanelStats extends Extension {
    enable() {
        const button = new PanelMenu.Button(0.16, '系统监控');
        this._button = button;
        button.add_style_class_name('panel-stats');
        this._frame = ringTargets(0, 0);
        this._rings = drawing(button, 'width: 16px; height: 16px;', (cr, w, h) =>
            drawRings(cr, w, h, this._frame));
        this._panelTicks = 0;
        this._history = {cpu: [], network: []};
        this._details = new Dashboard(button.menu, this._history, key => {
            if (key === 'network' && this._sample)
                this._sample.network = new Map();
            if (key === 'cpu') {
                this._sensors = {};
                this._refreshDetails(this._sensors);
            }
            if (this._history[key])
                this._history[key].length = 0;
        });
        button.menu.connect('open-state-changed', (_menu, open) => {
            // 每次展开重新取能耗基线，避免把菜单收起期间的负载算进去。
            this._sensors = open ? {} : null;
            this._details.setOpen(open);
            if (open) {
                if (this._sample)
                    this._details.update(this._sample);
                this._refreshDetails(this._sensors);
            }
        });
        Main.panel.addToStatusArea(this.uuid, button, 1, 'left');

        this._cancellable = new Gio.Cancellable();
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

    _updateRings(cpu, memory) {
        if (cpu === this._panelCpu && memory === this._panelMemory)
            return;

        this._panelCpu = cpu;
        this._panelMemory = memory;
        this._button.accessible_name = `CPU ${cpu ?? '–'}%，内存 ${memory ?? '–'}%`;

        this._stopAnimation();
        const from = this._frame;
        const to = ringTargets(cpu, memory);
        if (!this._rings.mapped || St.Settings.get().reducedMotion === St.ReducedMotion.REDUCE) {
            this._frame = to;
            this._rings.queue_repaint();
            return;
        }

        const start = GLib.get_monotonic_time();
        this._animationId = GLib.timeout_add(GLib.PRIORITY_DEFAULT, FRAME_MS, () => {
            const elapsed = (GLib.get_monotonic_time() - start) / 1000;
            this._frame = ringFrame(from, to, elapsed / TRANSITION_MS);
            this._rings.queue_repaint();
            if (elapsed < TRANSITION_MS)
                return GLib.SOURCE_CONTINUE;

            this._animationId = 0;
            return GLib.SOURCE_REMOVE;
        });
    }

    async _refreshDetails(sensors, readCpu = this._details.visible.cpu) {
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

        const [temperature, current] = await Promise.all([
            readNumber(paths.temperature, cancellable),
            readNumber(paths.energy, cancellable).then(energy =>
                energy === null ? null : {energy, time: GLib.get_monotonic_time()}),
        ]);
        if (sensors !== this._sensors)
            return;

        const watts = packageWatts(sensors.previous, current, paths.range);
        sensors.previous = current;
        sensors.reading = false;
        if (this._sample)
            this._details.update(this._sample, temperature, watts);
    }

    async _refresh(cancellable) {
        if (this._reading)
            return;
        this._reading = true;
        try {
            const previous = this._sample;
            const panelDue = !previous || (this._panelTicks + 1) * INTERVAL_MS >= PANEL_INTERVAL_MS;
            const {visible} = this._details;
            const plan = samplingPlan(visible, panelDue, !!this._sensors);
            const [stat, meminfo, network] = await Promise.all([
                plan.cpu ? read('/proc/stat', cancellable) : null,
                plan.memory ? read('/proc/meminfo', cancellable) : null,
                plan.network ? read('/proc/net/dev', cancellable).then(dev => activeNetwork(dev, cancellable)) : null,
            ]);
            if (cancellable.is_cancelled())
                return;

            const time = GLib.get_monotonic_time() / 1e6;
            const counters = stat ? cpuCounters(stat) : previous.counters;
            const cpu = stat ? cpuUsage(previous?.counters, counters) : previous.cpu;
            const memory = meminfo ? memoryUsage(meminfo) : previous.memory;
            const rates = network && networkRates(previous?.network, network, previous ? time - previous.time : 0);
            this._sample = {time, counters, cpu, memory, network, rates};
            if (previous) {
                if (visible.cpu && stat)
                    this._history.cpu.push({busy: cpu?.busy ?? 0, system: cpu?.system ?? 0});
                if (visible.network && rates)
                    this._history.network.push(rates);
                for (const history of Object.values(this._history)) {
                    if (history.length > HISTORY)
                        history.shift();
                }
            }

            if (previous) {
                this._panelTicks = panelDue ? 0 : this._panelTicks + 1;
                if (panelDue)
                    this._updateRings(cpu?.busy, memory?.percent);
            }
            if (this._sensors) {
                this._refreshDetails(this._sensors, plan.sensors);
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

    disable() {
        if (this._timer)
            GLib.Source.remove(this._timer);
        this._timer = 0;
        this._stopAnimation();
        this._cancellable?.cancel();
        this._sensors = this._sensorPaths = null;
        this._reading = false;
        this._details?.setOpen(false);
        this._button?.destroy();
        this._button = this._rings = this._details = this._frame = null;
        this._panelCpu = this._panelMemory = null;
        this._sample = this._history = this._cancellable = null;
    }
}
