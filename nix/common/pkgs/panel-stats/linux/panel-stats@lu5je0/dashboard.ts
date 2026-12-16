import Cairo from 'cairo';
import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Shell from 'gi://Shell';
import St from 'gi://St';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';

import {Details, ranges} from '../../shared/details.ts';
import {Monitor, terminate, watchTraffic, type DeviceSample, type LinuxProcess} from './monitor.ts';
import {chartMotion} from './linux.ts';
import {
    addPoint, cardKeys, chartReader, type Plot, sectionKeys, COLORS, formatBytes, formatCpu, formatGpu, formatMemory, formatRate,
    PANEL, preferences, processDisplay, SECTIONS, WORKER_SECTIONS,
} from '../../shared/stats.ts';

import type {
    Card, Charts, DiskCounters, History, Network, Preferences, Reading, Section, Sort, Usage,
} from '../../shared/types.ts';

type Paint = (cr: Cairo.Context, width: number, height: number) => void;
type Tile = ReturnType<typeof card>;
type AppProcess = LinuxProcess & {app?: Shell.App; title: string; icon?: string};
type Choice = 'statusTheme';

// Shell 51 用选项对象控制过渡，并允许传 null 解除锚定。@girs 仍声明为旧签名。
type PanelMenu = PopupMenu.PopupMenu & {
    open(options: {animate: boolean}): void;
    close(options: {animate: boolean}): void;
    actor: {setPosition(anchor: null, alignment: number): void};
};

const CENTER = Clutter.ActorAlign.CENTER;
const END = Clutter.ActorAlign.END;
const BOLD = 'font-weight: 600;';
const {width: CONTENT_WIDTH, rows: ROWS, rowHeight: ROW_HEIGHT, rowGap: ROW_GAP} = PANEL;
const PREFS = GLib.build_filenamev([GLib.get_user_config_dir(), 'panel-stats.json']);

function loadPreferences() {
    try {
        const [, bytes] = GLib.file_get_contents(PREFS);
        return preferences(JSON.parse(new TextDecoder().decode(bytes)));
    } catch {
        return preferences();
    }
}

const ICONS = Gio.File.new_for_uri(import.meta.url).get_parent()!.get_child('icons');

function add<T extends Clutter.Actor>(parent: Clutter.Actor, child: T): T {
    parent.add_child(child);
    return child;
}

function box(parent: Clutter.Actor, style = '', vertical = false, style_class = '') {
    return add(parent, new St.BoxLayout({
        orientation: vertical ? Clutter.Orientation.VERTICAL : Clutter.Orientation.HORIZONTAL,
        style, style_class,
    }));
}

function label(parent: Clutter.Actor, text: string, style = '') {
    return add(parent, new St.Label({text, style, y_align: CENTER}));
}

function detail(parent: Clutter.Actor, text: string) {
    return add(parent, new St.Label({text, y_align: CENTER, style_class: 'stats-detail'}));
}

function field(parent: Clutter.Actor, width: number) {
    const value = new St.Label({x_expand: true, x_align: END, y_align: CENTER, style_class: 'stats-detail'});
    add(parent, new St.Bin({child: value, x_expand: false, style: `font-size: 11px; min-width: ${width}em;`}));
    return value;
}

function icon(name: string, size = 16) {
    const file = ICONS.get_child(`${name}.svg`);
    return new St.Icon({gicon: new Gio.FileIcon({file}), icon_size: size, y_align: CENTER});
}

function button(parent: Clutter.Actor, text: string, action: () => void, symbol?: string, plain = false) {
    const control = add(parent, new St.Button({
        accessible_name: text, can_focus: true, y_align: CENTER, style_class: plain ? 'stats-button plain' : 'stats-button',
        child: symbol ? icon(symbol) : new St.Label({text}),
    }));
    control.style = symbol ? 'width: 26px; height: 26px;' :
        (plain ? 'width: 50px; height: 22px; font-size: 11px;' : 'padding: 3px 7px; font-size: 11px;');
    control.connect('clicked', action);
    return control;
}

function divider(parent: Clutter.Actor) {
    return add(parent, new St.Widget({style_class: 'stats-divider'}));
}

function drawing(parent: Clutter.Actor, height: number, paint: Paint) {
    const area = add(parent, new St.DrawingArea({x_expand: true, style: `height: ${height}px;`}));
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

function rgb(hex: string): [number, number, number] {
    const n = Number.parseInt(hex.slice(1), 16);
    return [(n >> 16) / 255, ((n >> 8) & 255) / 255, (n & 255) / 255];
}

function color(cr: Cairo.Context, hex: string, opacity = 1) {
    cr.setSourceRGBA(...rgb(hex), opacity);
}

export function canAnimate(actor: Clutter.Actor) {
    const settings = St.Settings.get();
    return actor.mapped && settings.enable_animations && settings.reduced_motion !== St.ReducedMotion.REDUCE;
}

function transform(actor: Clutter.Actor, scale: number, offset: number, animate: boolean) {
    actor.save_easing_state();
    actor.set_easing_duration(animate ? PANEL.transitionMs : 0);
    actor.set_easing_mode(Clutter.AnimationMode.EASE_OUT_QUAD);
    actor.scale_x = scale;
    actor.translation_x = offset;
    actor.restore_easing_state();
}

function transition(actor: Clutter.Actor, frame: (t: number) => void) {
    const timeline = Clutter.Timeline.new_for_actor(actor, PANEL.transitionMs);
    timeline.set_progress_mode(Clutter.AnimationMode.EASE_OUT_QUAD);
    let last = 0;
    timeline.connect('new-frame', () => {
        const elapsed = timeline.get_elapsed_time();
        if (elapsed - last < 30 && elapsed < PANEL.transitionMs)
            return;
        last = elapsed;
        frame(timeline.get_progress());
    });
    actor.connect('notify::mapped', () => {
        if (!actor.mapped && timeline.is_playing()) {
            timeline.stop();
            frame(1);
        }
    });
    actor.connect('destroy', () => timeline.stop());
    return (animate: boolean) => {
        timeline.stop();
        if (animate && canAnimate(actor)) {
            last = 0;
            timeline.rewind();
            timeline.start();
        } else {
            frame(1);
        }
    };
}

function plot(cr: Cairo.Context, width: number, height: number, {base, lines}: Plot, t: number, shift: number, large = false) {
    const y = (value: number) => large ? value * height : 1 + value * (height - 2);
    color(cr, COLORS.text, large ? 0.32 : 0.12);
    cr.rectangle(0, y(base) - (large ? 0.5 : 0), width, 1);
    cr.fill();
    for (const {color: tint, opacity, points, from} of lines) {
        const at = (i: number, axis: number) => {
            // 一次画入旧曲线和右端新增点。横向平移时由 Clutter 裁掉两端越界的部分。
            if (shift && from && i < points.length - 1)
                return axis === 0 ? from[i][0] / (1 + shift) : from[i][1];
            const end = points[i][axis];
            return from && t < 1 ? end + (from[i][axis] - end) * (1 - t) : end;
        };
        const start = width * at(0, 0);
        cr.moveTo(start, y(at(0, 1)));
        for (let i = 1; i < points.length; i++)
            cr.lineTo(width * at(i, 0), y(at(i, 1)));
        cr.setLineJoin(Cairo.LineJoin.ROUND);
        cr.setLineWidth(large ? 1.4 : 1.05);
        color(cr, tint);
        cr.strokePreserve();
        cr.lineTo(width, y(base));
        cr.lineTo(start, y(base));
        if (large) {
            const fill = new Cairo.LinearGradient(0, y(base), 0, y(0));
            const channels = rgb(tint);
            fill.addColorStopRGBA(0, ...channels, 0.055);
            fill.addColorStopRGBA(1, ...channels, 0.28);
            cr.setSource(fill);
        } else {
            color(cr, tint, opacity);
        }
        cr.fill();
        if (large) {
            color(cr, tint);
            cr.arc(width, y(points.at(-1)![1]), 2.2, 0, Math.PI * 2);
            cr.fill();
        }
    }
}

const TICK_HEIGHT = 18;

function detailPlot(cr: Cairo.Context, width: number, height: number, chart: ReturnType<Details['view']>['chart']) {
    const scale = St.ThemeContext.get_for_stage(global.stage).scale_factor;
    cr.scale(scale, scale);
    const w = width / scale - 3;
    const h = height / scale - TICK_HEIGHT;
    cr.translate(0, TICK_HEIGHT / 2);
    cr.setLineWidth(0.7);
    cr.setDash([2.6, 3.4], 0);
    chart.ticks.forEach((_, i) => {
        const y = h * i / 4;
        if (i / 4 !== chart.base) {
            color(cr, COLORS.text, i % 2 ? 0.15 : 0.2);
            cr.moveTo(0, y);
            cr.lineTo(w, y);
            cr.stroke();
        }
    });
    cr.setDash([], 0);
    plot(cr, w, h, chart, 1, 0, true);
}

function meter(cr: Cairo.Context, width: number, height: number, percent: number, tint: string) {
    const r = height / 2;
    cr.setLineWidth(height);
    cr.setLineCap(Cairo.LineCap.ROUND);
    color(cr, tint, 0.16);
    cr.moveTo(r, r);
    cr.lineTo(width - r, r);
    cr.stroke();
    if (percent > 0) {
        color(cr, tint);
        cr.moveTo(r, r);
        cr.lineTo(r + (width - height) * Math.min(100, percent) / 100, r);
        cr.stroke();
    }
}

function card(parent: Clutter.Actor, key: Card, read: () => Plot | number) {
    const surface = key === 'cpu' ? COLORS.cpuCard : key === 'memory' ? COLORS.memoryCard : COLORS.card;
    const control = add(parent, new St.Button({can_focus: true, accessible_name: SECTIONS[key] + '详情',
        x_expand: true, style: 'border-radius: 10px;'}));
    const tile = box(control, `background-color: ${surface}; min-height: ${PANEL.cardHeight - 16}px; ` +
        'padding: 8px 11px; spacing: 5px;', true, 'stats-card');
    const normal = tile.style;
    const highlight = () => tile.style = normal + (control.hover || control.has_key_focus()
        ? 'box-shadow: inset 0 0 0 1px ' + COLORS.link + ';' : '');
    for (const signal of ['notify::hover', 'key-focus-in', 'key-focus-out'] as const)
        control.connect(signal, highlight);
    const heading = box(tile, 'spacing: 5px; min-height: 20px;');
    add(heading, icon(key, 15));
    label(heading, SECTIONS[key], BOLD + 'font-size: 12px;').x_expand = true;
    const value = label(heading, '–', BOLD + (key === 'disk' || key === 'fan' ? 'font-size: 14px;' : 'font-size: 16px;'));
    let target = read();
    let from = 0, progress = 1, shift = 0;
    const percent = () => typeof target === 'number' ? from + (target - from) * progress : 0;
    const viewport = add(tile, new St.Widget({clip_to_allocation: true, layout_manager: new Clutter.BinLayout()}));
    const area = drawing(viewport, typeof target === 'number' ? 5 : 18, (cr, w, h) => {
        if (typeof target === 'number')
            meter(cr, w, h, percent(), COLORS[key]);
        else
            plot(cr, w, h, target, progress, shift);
    });
    if (typeof target === 'number')
        viewport.style = 'margin: 6px 0 7px;';
    const play = transition(area, t => {
        progress = t;
        area.queue_repaint();
    });
    const refresh = () => {
        const next = read();
        if (next === target)
            return;
        from = percent();
        target = next;
        if (typeof next !== 'number') {
            const motion = canAnimate(area) && area.width > 0 ? chartMotion(next) : null;
            shift = motion?.shift ?? 0;
            transform(area, motion?.scale ?? 1, 0, false);
            if (motion) {
                play(false);
                transform(area, 1 + shift, -shift * area.width, true);
                return;
            }
        }
        play(typeof next === 'number' || !!next.lines[0]?.from);
    };
    const footer = box(tile, 'spacing: 0;');
    return {tile: control, value, refresh, footer};
}

function networkName(network: Network) {
    const names = [...network.keys()].map(name =>
        name.startsWith('wl') ? 'Wi-Fi' : /^(en|eth)/.test(name) ? '以太网' : name);
    return [...new Set(names)].join(' · ') || '未连接';
}

const APP_NAMES: Record<string, [string, string]> = {
    chrome: ['Google Chrome', 'google-chrome'],
    'google-chrome': ['Google Chrome', 'google-chrome'],
    chromium: ['Chromium', 'chromium'],
    firefox: ['Firefox', 'firefox'],
    code: ['Code', 'vscode'],
    'gnome-shell': ['GNOME Shell', 'start-here-symbolic'],
    'gnome-shell-wr': ['GNOME Shell', 'start-here-symbolic'],
    python: ['Python', 'python'],
    telegram: ['Telegram', 'org.telegram.desktop'],
    kitty: ['Kitty', 'kitty'],
    chatgpt: ['ChatGPT', 'chatgpt'],
    nautilus: ['文件', 'org.gnome.Nautilus'],
};

function identify(rows: LinuxProcess[]): AppProcess[] {
    const apps = new Map<number, Shell.App>();
    for (const app of Shell.AppSystem.get_default().get_running()) {
        for (const pid of app.get_pids())
            apps.set(pid, app);
    }
    return rows.map(row => {
        const key = row.name.toLowerCase().replace(/[0-9.]+$/, '');
        const known = Object.hasOwn(APP_NAMES, key) ? APP_NAMES[key] : null;
        const app = apps.get(row.pid);
        const title = app?.get_name() ?? known?.[0] ?? row.name;
        return {...row, app, title, icon: known?.[1]};
    });
}

class ProcessRow {
    private actor: St.Widget;
    private fill: St.Widget;
    private width = 0;
    private icon: St.Bin;
    private title: St.Label;
    private pid: St.Label;
    private value: St.Label;
    private end: St.Button;
    private row: AppProcess | null = null;

    constructor(parent: Clutter.Actor, request: (row: AppProcess | null) => void) {
        const line = this.actor = box(parent, `height: ${ROW_HEIGHT}px; spacing: 6px; padding-right: 5px;`);
        line.reactive = line.track_hover = true;
        const slot = add(line, new St.Widget({layout_manager: new Clutter.BinLayout(),
            y_align: CENTER, style: 'width: 26px; height: 26px;'}));
        this.icon = add(slot, new St.Bin({x_align: CENTER, y_align: CENTER}));
        this.end = button(slot, '结束进程', () => request(this.row), 'end', true);
        line.connect('notify::hover', () => this.updateAction());
        this.end.connect('key-focus-in', () => this.updateAction());
        this.end.connect('key-focus-out', () => this.updateAction());
        this.title = label(line, '', 'font-size: 12px;');
        this.title.x_expand = true;
        this.pid = new St.Label({x_align: END, y_align: CENTER, style_class: 'stats-pid', style: 'font-size: 10.5px;'});
        add(line, new St.Bin({child: this.pid, y_align: CENTER, style: 'width: 72px;'}));
        this.fill = new St.Widget({x_expand: true, y_expand: true, scale_x: 0,
            style_class: 'stats-fill'});
        add(line, new St.Bin({child: this.fill, y_align: CENTER,
            style_class: 'stats-track', style: `width: ${PANEL.processBarWidth}px; height: 3px;`}));
        this.value = new St.Label({x_align: END, y_align: CENTER, style: BOLD + 'font-size: 12px;'});
        add(line, new St.Bin({child: this.value, y_align: CENTER, style: 'width: 65px;'}));
    }

    private updateAction() {
        const show = this.end.can_focus && (this.actor.hover || this.end.has_key_focus());
        this.end.opacity = show ? 255 : 0;
        this.icon.visible = !show;
    }

    show(row: AppProcess | undefined, sort: Sort, max: number) {
        this.actor.visible = !!row;
        if (!row) {
            this.row = null;
            return;
        }
        if (row.pid !== this.row?.pid || row.start !== this.row?.start ||
            row.title !== this.row?.title || row.app !== this.row?.app) {
            this.title.text = row.title;
            this.pid.text = `PID ${row.pid}`;
            const app = row.app ?? (row.icon && Shell.AppSystem.get_default().lookup_app(row.icon + '.desktop'));
            this.icon.child = app ? app.create_icon_texture(21) : row.icon
                ? new St.Icon({icon_name: row.icon, icon_size: 20, y_align: CENTER}) : icon('terminal', 21);
        }
        if (row.canEnd !== this.row?.canEnd || row.pid !== this.row?.pid || row.title !== this.row?.title) {
            this.end.reactive = this.end.can_focus = row.canEnd;
            this.updateAction();
            this.end.accessible_name = row.canEnd ? `结束 ${row.title} ${row.pid}` : '受保护的进程';
        }
        const {value, width} = processDisplay(row, sort, max);
        if (this.value.text !== value)
            this.value.text = value;
        if (width !== this.width) {
            this.width = width;
            transform(this.fill, width / PANEL.processBarWidth, 0, !!this.row && canAnimate(this.fill));
        }
        this.row = row;
    }
}

class DetailPage {
    private range = 60;
    private column = 0;
    private search: St.Entry;
    private primary: St.Label;
    private secondary: St.Label;
    private ticks: St.Label[];
    private axis: St.Label;
    private note: St.Label;
    private chart: St.DrawingArea;
    private data: ReturnType<Details['view']>;
    private fields: St.BoxLayout;
    private coreGrid: St.BoxLayout;
    private cores: [St.Label, St.DrawingArea][] = [];
    private info: [St.BoxLayout, St.Label, St.Label][] = [];
    private table: St.BoxLayout;
    private sort: St.Button[];
    private cells: St.Label[][] = [];
    private tabs: St.Button[] = [];
    private periods: St.Button[];

    constructor(parent: St.BoxLayout, private model: Details, private status: St.Label, change: (connection: boolean) => void) {
        this.data = model.view();
        const surface = model.key === 'memory' ? COLORS.memoryCard : COLORS.cpuCard;
        const top = box(parent, 'padding: 12px; spacing: 8px; background-color: ' + surface + ';', true, 'stats-card');
        const header = box(top, 'spacing: 4px;');
        label(header, model.key === 'network' ? '全局网速' : '实时趋势', BOLD).x_expand = true;
        this.periods = ranges.map((seconds, i) => button(header, ['1 分钟', '5 分钟', '1 小时'][i], () => {
            this.range = seconds;
            this.refresh();
        }));
        const values = box(top);
        this.primary = label(values, '', BOLD + 'font-size: 18px;');
        this.primary.x_expand = true;
        this.secondary = label(values, '');
        const graph = box(top, 'spacing: 8px;');
        const tickColumn = box(graph, '', true);
        this.ticks = this.data.chart.ticks.map(tick => {
            const value = new St.Label({text: tick.text, x_align: END, y_align: CENTER,
                style: `font-size: 10px; color: ${tick.color};`});
            add(tickColumn, new St.Bin({child: value, style: `height: ${TICK_HEIGHT}px;`}));
            return value;
        });
        const trend = box(graph, '', true);
        trend.x_expand = true;
        this.chart = drawing(trend, this.ticks.length * TICK_HEIGHT, (cr, w, h) => detailPlot(cr, w, h, this.data.chart));
        const axis = box(trend);
        this.axis = detail(axis, '');
        this.axis.x_expand = true;
        detail(axis, '现在');
        this.note = detail(top, '');
        if (model.key === 'network') {
            const tabs = box(parent, 'padding: 3px; border-radius: 8px;', false, 'stats-tabs');
            this.tabs = ['连接信息', '进程流量'].map((text, i) => {
                const connection = i === 0;
                const tab = button(tabs, text, () => {
                    if (model.connection !== connection)
                        change(connection);
                }, undefined, true);
                tab.x_expand = true;
                tab.style = 'height: 24px; font-size: 12px;';
                return tab;
            });
        }
        this.fields = box(parent, 'padding: 8px 12px;', true, 'stats-card');
        this.coreGrid = box(this.fields, 'spacing: 5px; padding: 3px 0 6px;', true);
        this.table = box(parent, 'spacing: 4px;', true);
        this.table.y_expand = true;
        this.search = add(this.table, new St.Entry({hint_text: '搜索进程或 PID', can_focus: true, style_class: 'stats-search'}));
        this.search.set_primary_icon(icon('search', 14));
        this.search.clutter_text.connect('text-changed', () => this.refresh());
        const headings = box(this.table);
        detail(headings, '进程').x_expand = true;
        detail(headings, 'PID').style = 'width: 35px;';
        this.sort = [0, 1].map(i => {
            const control = button(headings, '排序', () => {
                if (this.column === i)
                    return;
                this.column = i;
                this.refresh();
            }, undefined, true);
            control.style = 'width: 82px; height: 24px; font-size: 11px;';
            return control;
        });
        divider(this.table);
        const list = box(this.table, '', true);
        list.y_expand = true;
        list.layout_manager.homogeneous = true;
        // 在布局完成后按剩余高度分配行，避免在分配尺寸时修改子节点。
        let resize = 0;
        list.connect('notify::height', () => {
            if (resize)
                return;
            resize = GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, () => {
                resize = 0;
                const scale = St.ThemeContext.get_for_stage(global.stage).scale_factor;
                if (list.mapped && list.height > 0)
                    this.resizeRows(list, Math.max(1, Math.floor(list.height / (25 * scale))));
                return GLib.SOURCE_REMOVE;
            });
        });
        list.connect('destroy', () => {
            if (resize)
                GLib.Source.remove(resize);
        });
        this.resizeRows(list, ROWS);
    }

    private resizeRows(list: St.BoxLayout, count: number) {
        if (count === this.cells.length)
            return;
        list.destroy_all_children();
        this.cells = Array.from({length: count}, () => {
            const row = box(list);
            row.y_expand = true;
            return [126, 54, 82, 82].map((width, i) => {
                if (!i)
                    return label(row, '', 'width: ' + width + 'px; font-size: 12px;');
                const slot = add(row, new St.Bin({style: 'width: ' + width + 'px;'}));
                return label(slot, '', 'font-size: 11px; color: ' + [COLORS.pid, this.data.tint, this.data.other][i - 1] + ';');
            });
        });
        this.refresh();
    }

    refresh() {
        const data = this.data = this.model.view(this.range, this.search.text, this.column, this.cells.length);
        this.periods.forEach((control, i) => control.checked = ranges[i] === this.range);
        this.tabs.forEach((tab, i) => tab.checked = this.model.connection === (i === 0));
        this.primary.text = data.primary;
        this.primary.style = BOLD + 'font-size: 18px; color: ' + data.tint + ';';
        this.secondary.text = data.secondary;
        this.secondary.style = 'font-size: 13px; color: ' + data.other + ';';
        this.ticks.forEach((label, i) => label.text = data.chart.ticks[i].text);
        this.axis.text = (this.range === 3600 ? '1 小时' : this.range / 60 + ' 分钟') + '前';
        this.note.visible = !!data.note;
        this.note.text = data.note;
        this.chart.queue_repaint();
        this.table.visible = data.table;
        this.fields.visible = !data.table && !!(data.info.length || data.cores.length);
        const fields = data.info;
        this.coreGrid.visible = data.cores.length > 0;
        if (this.cores.length !== data.cores.length) {
            this.coreGrid.destroy_all_children();
            this.cores = [];
            const columns = data.cores.length > 16 ? 6 : 4;
            for (let i = 0; i < data.cores.length; i += columns) {
                const row = box(this.coreGrid, columns === 6 ? 'spacing: 6px;' : 'spacing: 12px;');
                row.layout_manager.homogeneous = true;
                for (let j = i; j < i + columns; j++) {
                    const col = box(row, 'spacing: 3px;', true);
                    col.x_expand = true;
                    if (j >= data.cores.length)
                        continue;
                    const header = box(col);
                    const index = detail(header, '#' + j);
                    index.x_expand = true;
                    if (columns === 6)
                        index.style = 'font-size: 9px;';
                    const value = label(header, '', columns === 6 ? 'font-size: 10px;' : 'font-size: 11px;');
                    const bar = drawing(col, 4, (cr, w, h) => meter(cr, w, h, this.data.cores[j], COLORS.cpu));
                    this.cores.push([value, bar]);
                }
            }
        }
        this.cores.forEach(([label, bar], i) => {
            label.text = data.cores[i] < 0 ? '–' : data.cores[i] + '%';
            bar.queue_repaint();
        });
        while (this.info.length < fields.length) {
            const row = box(this.fields, 'height: 25px; spacing: 6px;');
            const name = label(row, '', 'font-size: 12px;');
            name.x_expand = true;
            this.info.push([row, name, detail(row, '')]);
        }
        this.info.forEach(([row, name, value], i) => {
            row.visible = i < fields.length;
            row.style_class = data.infoDividers.includes(i) ? 'stats-link-start' : '';
            [name.text, value.text] = fields[i] ?? ['', ''];
            name.style = 'font-size: 12px;' + (value.text ? '' : BOLD + 'color: ' + COLORS.link + ';');
            value.style = 'color: ' + (name.text === '协商速率' ? COLORS.link : COLORS.text) + ';';
        });
        if (!data.table)
            return;
        this.cells.forEach((row, i) => row.forEach((cell, j) => cell.text = data.rows[i]?.[j] ?? ''));
        this.sort.forEach((control, i) => {
            (control.child as St.Label).text = data.columns[i];
            control.checked = this.column === i;
        });
        this.status.text = (this.model.key === 'network' ? 'TCP + UDP    ' : '') + data.status;
    }
}

export class Dashboard {
    private model = new Details();
    private page?: DetailPage;
    private pageBody: St.BoxLayout;
    private stopTraffic?: () => void;
    private home!: St.Button;
    private heading!: St.Label;
    private cpuName!: St.Label;
    private listHeader!: St.BoxLayout;
    private processList!: St.BoxLayout;
    private logo!: St.Icon;
    private version = 0;

    readonly prefs = loadPreferences();
    readonly visible = this.prefs.visible;
    private menu: PanelMenu;
    private onChange: (key: Section | Choice) => void;
    private sort: Sort = 'cpu';
    private processes: AppProcess[] = [];
    private fanHistory: Charts['fan'] = [];
    private enabled: Section[] = [];
    private monitor: Monitor | null = null;
    private failed = false;
    private pending: AppProcess | null = null;
    private repositionId = 0;
    private used = 0;
    private switches = new Map<Section, St.Button>();
    private handle: St.Bin;
    private scroll: St.ScrollView;
    private overview: St.BoxLayout;
    private listSection: St.BoxLayout;
    private noItems: St.Label;
    private lines!: St.BoxLayout[];
    private rows!: ProcessRow[];
    private search!: St.Entry;
    private pin!: St.Button;
    private settings!: St.Button;
    private back!: St.Button;
    private cpuTab!: St.Button;
    private ramTab!: St.Button;
    private cancel!: St.Button;
    private accept!: St.Button;
    private launch!: St.Button;
    private options!: St.BoxLayout;
    private grid!: St.BoxLayout;
    private hidden!: St.BoxLayout;
    private cpuDetail!: St.Label;
    private bytes!: St.Label;
    private up!: St.Label;
    private down!: St.Label;
    private free!: St.Label;
    private vram!: St.Label;
    private gpuTemp!: St.Label;
    private gpuPower!: St.Label;
    private channel!: St.Label;
    private empty!: St.Label;
    private status!: St.Label;
    private cpu!: Tile;
    private memory!: Tile;
    private network!: Tile;
    private disk!: Tile;
    private gpu!: Tile;
    private fan!: Tile;

    constructor(menu: PopupMenu.PopupMenu, history: History, onChange: (key: Section | Choice) => void,
        private onMonitoring: (active: boolean) => void) {
        this.menu = menu as PanelMenu;
        this.onChange = onChange;
        menu.actor.add_style_class_name('panel-stats-menu');
        this.handle = add(menu.box, new St.Bin({
            visible: false, reactive: true, accessible_name: '拖动面板', style: 'height: 12px;',
            child: new St.Widget({x_align: CENTER, y_align: CENTER,
                style: 'width: 34px; height: 4px; border-radius: 2px; background-color: #818389;'}),
        }));
        const item = new PopupMenu.PopupBaseMenuItem({reactive: false, can_focus: false});
        item.style = 'font-size: 12px; padding: 5px 0;';
        menu.addMenuItem(item);
        const pages = new St.BoxLayout({orientation: Clutter.Orientation.VERTICAL,
            style: `width: ${CONTENT_WIDTH}px; padding: 1px 0;`});
        this.scroll = add(item, new St.ScrollView({child: pages, overlay_scrollbars: true,
            hscrollbar_policy: St.PolicyType.NEVER, vscrollbar_policy: St.PolicyType.AUTOMATIC}));
        const root = this.overview = box(pages, 'spacing: 8px;', true);
        this.toolbar(root);
        this.settingsPage(pages);
        this.cards(root, history);
        this.pageBody = box(root, 'spacing: 8px; min-height: 522px;', true);
        this.pageBody.hide();
        for (const key of cardKeys)
            this[key].tile.connect('clicked', () => this.showCard(key));
        this.setupDrag();
        this.listSection = box(root, 'spacing: 8px;', true);
        this.list(this.listSection);
        this.noItems = detail(root, '在设置中选择要显示的项目');
        divider(root);
        this.footer(root);
        this.launch.style = `color: ${COLORS.link}; font-weight: 500; font-size: 12px;`;
        (this.accept.child as St.Label).style = `color: ${COLORS.warning};`;
        this.layout();
    }

    toolbar(root: St.BoxLayout) {
        const tools = box(root, 'spacing: 8px; padding: 3px 0 5px 3px;');
        this.home = button(tools, '返回监控', () => this.showCard(), 'back');
        this.home.hide();
        this.logo = add(tools, icon('rings', 24));
        this.heading = label(tools, '系统监控', BOLD + 'font-size: 15px;');
        this.cpuName = detail(tools, '');
        this.cpuName.x_expand = true;
        this.pin = button(tools, '固定面板', () => this.togglePin(), 'pin', true);
        this.pin.connect('notify::checked', () => {
            this.pin.child = icon(this.pin.checked ? 'pin-fill' : 'pin');
            this.pin.accessible_name = this.pin.checked ? '取消固定' : '固定面板';
        });
        this.settings = button(tools, '监控设置', () => this.showSettings(true), 'settings', true);
    }

    settingsPage(pages: St.BoxLayout) {
        this.options = box(pages, 'spacing: 8px;', true);
        this.options.hide();
        const header = box(this.options);
        this.back = button(header, '返回监控', () => this.showSettings(false), 'back');
        const title = label(header, '监控设置', BOLD + 'font-size: 14px;');
        title.x_expand = true;
        title.x_align = CENTER;
        add(header, new St.Widget({style: 'width: 26px;'}));
        detail(this.options, '显示项目');
        const switches = box(this.options, 'padding: 0 12px; spacing: 0;', true, 'stats-card');
        for (const key of sectionKeys) {
            const name = SECTIONS[key];
            if (key !== 'cpu')
                divider(switches);
            const row = new St.BoxLayout({x_expand: true, style: 'spacing: 10px;'});
            add(row, icon(key));
            label(row, name, 'font-size: 13px;').x_expand = true;
            const knob = new St.Widget({style: 'width: 16px; height: 16px; border-radius: 8px; background-color: white;',
                x_expand: true, y_align: CENTER});
            const track = add(row, new St.Bin({child: knob, y_align: CENTER}));
            const control = add(switches, new St.Button({accessible_name: name, child: row, can_focus: true,
                x_expand: true}));
            const paint = () => {
                control.style = `height: ${PANEL.settingHeight - 1}px; border-radius: 6px;` +
                    (control.hover || control.has_key_focus() ? 'background-color: rgba(153,195,238,0.12);' : '');
                knob.x_align = control.checked ? END : Clutter.ActorAlign.START;
                track.style = 'width: 30px; height: 16px; padding: 2px; border-radius: 10px; ' +
                    `background-color: ${control.checked ? COLORS.switchOn : COLORS.switchOff};`;
            };
            control.connect('clicked', () => this.toggle(key));
            for (const signal of ['notify::hover', 'notify::checked', 'key-focus-in', 'key-focus-out'] as const)
                control.connect(signal, paint);
            control.checked = this.visible[key];
            paint();
            this.switches.set(key, control);
        }
        detail(this.options, '通用');
        this.choiceRow('状态栏主题', 'statusTheme', [['dark', '深底'], ['white', '浅底']]);
    }

    choiceRow<K extends Choice>(title: string, key: K, options: [Preferences[K], string][]) {
        const row = box(this.options, 'padding: 12px; spacing: 6px;', false, 'stats-card');
        label(row, title, 'font-size: 12px;').x_expand = true;
        const choices = options.map(([value, text]) => {
            const choice = button(row, text, () => {
                if (this.prefs[key] === value)
                    return;
                this.prefs[key] = value;
                for (const other of choices)
                    other.checked = other === choice;
                this.save();
                this.onChange(key);
            });
            choice.checked = value === this.prefs[key];
            return choice;
        });
    }

    showCard(key?: Card, tab?: boolean) {
        this.version++;
        this.stopTraffic?.();
        this.stopTraffic = undefined;
        const same = key && this.model.key === key;
        this.model.select(key, tab);
        const {connection} = this.model;
        if (!same) {
            this.page = undefined;
            this.pageBody.destroy_all_children();
        }
        this.home.visible = this.pageBody.visible = !!key;
        this.grid.visible = !key && cardKeys.some(k => this.visible[k]);
        const ranked = key === 'cpu' || key === 'memory';
        this.cpuName.text = '';
        this.pageBody.style = ranked ? 'spacing: 8px;' : 'spacing: 8px; min-height: 522px;';
        this.listSection.visible = ranked || (!key && this.visible.processes);
        this.listHeader.visible = !ranked;
        this.processList.style = this.listStyle(ranked ? PANEL.detailRows : ROWS);
        this.logo.visible = !key;
        this.heading.text = key ? SECTIONS[key] + '详情' : '系统监控';
        this.scroll.vadjustment?.set_value(0);
        this.confirm(null);
        if (key) {
            if (!ranked)
                this.status.text = '实时监控';
            this.page ??= new DetailPage(this.pageBody, this.model, this.status, tab => this.showCard(key, tab));
            this.page.refresh();
            this.home.grab_key_focus();
            if (key === 'network' && !connection) {
                this.stopTraffic = watchTraffic((rows, error) => {
                    this.model.traffic(rows, error);
                    this.page?.refresh();
                });
            }
            this.poll(true);
        }
    }

    showSettings(show: boolean) {
        this.confirm(null);
        if (show) {
            const scale = St.ThemeContext.get_for_stage(global.stage).scale_factor;
            this.options.style = `spacing: 8px; min-height: ${Math.round(this.overview.height / scale)}px;`;
        }
        this.overview.visible = !show;
        this.options.visible = show;
        this.setMonitoring(!show);
        this.scroll.vadjustment?.set_value(0);
        (show ? this.back : this.settings).grab_key_focus();
    }

    save() {
        try {
            GLib.file_set_contents(PREFS, JSON.stringify(this.prefs));
        } catch (error) {
            Main.notify('无法保存面板设置', error instanceof Error ? error.message : String(error));
        }
    }

    layout() {
        let count = 0;
        for (const key of cardKeys) {
            const tile = this[key].tile;
            const line = this.visible[key] ? this.lines[Math.floor(count++ / 2)] : this.hidden;
            tile.get_parent()?.remove_child(tile);
            line.add_child(tile);
        }
        this.lines.forEach((line, i) => line.visible = i * 2 < count);
        this.grid.visible = count > 0;
        this.noItems.visible = count === 0 && !this.visible.processes;
        this.listSection.visible = this.visible.processes;
        this.enabled = WORKER_SECTIONS.filter(key => this.visible[key]);
    }

    toggle(key: Section) {
        this.visible[key] = !this.visible[key];
        if (key !== 'processes')
            this.model.clearHistory(key);
        this.switches.get(key)!.checked = this.visible[key];
        this.layout();
        this.save();
        this.onChange(key);
        if (key === 'processes') {
            this.processes = [];
            this.search.text = '';
            this.confirm(null);
        }
    }

    setupDrag() {
        const {actor} = this.menu;
        // 卡片上的短按进入详情，固定后拖过阈值才移动面板。
        for (const target of [this.handle, this.grid]) {
            const pan = new Clutter.PanGesture();
            pan.set_required_button(Clutter.BUTTON_PRIMARY);
            pan.set_begin_threshold(target === this.grid ? 8 : 0);
            let startX = 0, startY = 0;
            pan.connect('recognize', () => {
                startX = actor.x;
                startY = actor.y;
            });
            pan.connect('pan-update', () => {
                const delta = pan.get_accumulated_delta_abs();
                this.movePanel(startX + delta.get_x(), startY + delta.get_y(), global.display.get_current_monitor());
            });
            target.add_action(pan);
        }

        const keepVisible = () => {
            if (!this.pin.checked || this.repositionId)
                return;
            // 高度通知发生在布局分配中，等分配结束后再调整位置。
            this.repositionId = GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, () => {
                this.repositionId = 0;
                this.movePanel(actor.x, actor.y, Main.layoutManager.findIndexForActor(actor));
                return GLib.SOURCE_REMOVE;
            });
        };
        actor.connect('notify::height', keepVisible);
        global.display.connectObject('workareas-changed', keepVisible, actor);
    }

    movePanel(x: number, y: number, monitor: number) {
        const {actor} = this.menu;
        const area = Main.layoutManager.getWorkAreaForMonitor(monitor);
        actor.set_position(
            Math.max(area.x, Math.min(Math.round(x), area.x + area.width - actor.width)),
            Math.max(area.y, Math.min(Math.round(y), area.y + area.height - actor.height)));
    }

    togglePin() {
        // 先正常关闭以释放模态抓取，再将固定的弹窗作为非模态面板打开。
        const {key, connection} = this.model;
        const pinned = this.pin.checked;
        const {actor} = this.menu;
        const {x, y} = actor;
        this.menu.close({animate: false});
        if (!pinned) {
            Main.panel.menuManager.removeMenu(this.menu);
            Main.layoutManager.trackChrome(actor);
            this.pin.checked = true;
        }
        this.menu.open({animate: false});
        if (key)
            this.showCard(key, connection);
        if (!pinned) {
            // open() 会重新绑定顶栏锚点，解除后才能在刷新和布局变化时保留拖动位置。
            actor.setPosition(null, 0.5);
            actor.set_position(x, y);
        }
    }

    cards(root: St.BoxLayout, history: History) {
        const grid = this.grid = box(root, `spacing: ${PANEL.cardGap}px;`, true);
        const pair = () => {
            const line = box(grid, `spacing: ${PANEL.columnGap}px;`);
            line.layout_manager.homogeneous = true;
            return line;
        };
        const read = chartReader();
        const plotter = <K extends keyof Charts>(kind: K, samples: Charts[K]) => () => read(kind, samples);
        const top = pair();
        this.cpu = card(top, 'cpu', plotter('cpu', history.cpu));
        this.cpuDetail = detail(this.cpu.footer, '');
        this.cpuDetail.x_expand = true;
        this.memory = card(top, 'memory', () => this.used);
        this.bytes = detail(this.memory.footer, '– / – GiB');

        const middle = pair();
        this.network = card(middle, 'network', plotter('network', history.network));
        this.network.value.style = 'font-size: 12px;';
        this.down = detail(this.network.footer, '↓ –');
        this.down.x_expand = true;
        this.down.style = 'color: ' + COLORS.down + ';';
        this.up = detail(this.network.footer, '↑ –');
        this.up.style = 'color: ' + COLORS.network + ';';
        this.disk = card(middle, 'disk', plotter('disk', this.model.diskHistory));
        this.free = detail(this.disk.footer, '可用 –');

        const bottom = pair();
        this.gpu = card(bottom, 'gpu', () => this.model.gpuBusy ?? 0);
        this.vram = field(this.gpu.footer, 4.2);
        detail(this.gpu.footer, '  · ');
        this.gpuTemp = field(this.gpu.footer, 3.1);
        detail(this.gpu.footer, '  · ');
        this.gpuPower = field(this.gpu.footer, 3.2);
        this.fan = card(bottom, 'fan', plotter('fan', this.fanHistory));
        this.channel = detail(this.fan.footer, '主板风扇');
        this.lines = [top, middle, bottom];
        this.hidden = box(grid);
        this.hidden.hide();
    }

    private listStyle(count: number) {
        const height = count * ROW_HEIGHT + (count - 1) * ROW_GAP;
        return `spacing: ${ROW_GAP}px; min-height: ${height}px;`;
    }

    list(root: St.BoxLayout) {
        const header = this.listHeader = box(root, 'spacing: 10px; padding-top: 6px;');
        this.search = add(header, new St.Entry({hint_text: '搜索进程或 PID', x_expand: true,
            can_focus: true, style_class: 'stats-search'}));
        this.search.set_primary_icon(icon('search', 14));
        this.search.clutter_text.connect('text-changed', () => this.confirm(null));
        const tabs = box(header, 'padding: 2px; border-radius: 8px;', false, 'stats-tabs');
        tabs.y_align = CENTER;
        this.cpuTab = button(tabs, 'CPU ↓', () => this.changeSort('cpu'), undefined, true);
        this.ramTab = button(tabs, '内存', () => this.changeSort('rss'), undefined, true);
        this.cpuTab.checked = true;
        const list = this.processList = box(root, this.listStyle(ROWS), true);
        this.empty = detail(list, '正在读取进程…');
        this.empty.x_align = CENTER;
        this.rows = Array.from({length: PANEL.detailRows}, () => new ProcessRow(list, row => this.confirm(row)));
    }

    changeSort(sort: Sort) {
        this.sort = sort;
        this.cpuTab.checked = sort === 'cpu';
        (this.cpuTab.child as St.Label).text = this.cpuTab.checked ? 'CPU ↓' : 'CPU';
        this.ramTab.checked = sort === 'rss';
        (this.ramTab.child as St.Label).text = this.ramTab.checked ? '内存 ↓' : '内存';
        this.confirm(null);
    }

    footer(root: St.BoxLayout) {
        const footer = box(root, 'spacing: 6px; height: 23px;');
        this.status = detail(footer, '');
        this.status.style_class = 'stats-pid';
        this.status.x_expand = true;
        this.cancel = button(footer, '取消', () => this.confirm(null));
        this.accept = button(footer, '确认结束', () => this.endProcess());
        this.launch = add(footer, new St.Button({label: '系统监视器 ↗', can_focus: true,
            y_align: CENTER}));
        this.launch.connect('clicked', () => {
            const app = Shell.AppSystem.get_default().lookup_app('io.missioncenter.MissionCenter.desktop');
            if (app) {
                this.menu.close();
                app.activate();
            } else {
                this.status.text = '未找到 Mission Center';
            }
        });
        this.confirm(null);
    }

    confirm(row: AppProcess | null) {
        this.pending = row;
        this.accept.visible = this.cancel.visible = !!row;
        this.launch.visible = !row;
        if (row)
            this.status.text = `结束 PID ${row.pid}（${row.title}）？`;
        else
            this.render();
    }

    async endProcess() {
        const row = this.pending;
        if (!row?.canEnd)
            return;
        this.confirm(null);
        const monitor = this.monitor;
        try {
            await terminate(row);
            if (monitor === this.monitor)
                this.poll(true);
        } catch (error) {
            Main.notify('无法结束进程', `${row.title}（${row.pid}） · ${error instanceof Error ? error.message : String(error)}`);
        }
    }

    render() {
        if (this.pending)
            return;
        const {top, sort} = this.model.processList(this.processes, this.search.text, this.sort);
        this.empty.visible = !top.length;
        this.empty.text = this.processes.length ? '没有匹配的进程' : '正在读取进程…';
        if (this.listSection.visible || !this.model.key)
            this.status.text = this.listSection.visible ? `${this.processes.length} 个进程` : '';
        const max = top[0]?.[sort] || 1;
        this.rows.forEach((row, i) => row.show(top[i], sort, max));
    }

    setOpen(open: boolean) {
        if (!open) {
            this.setMonitoring(false);
            this.pending = null;
            if (this.pin.checked) {
                if (this.repositionId) {
                    GLib.Source.remove(this.repositionId);
                    this.repositionId = 0;
                }
                this.pin.checked = false;
                this.handle.visible = this.grid.reactive = false;
                Main.layoutManager.untrackChrome(this.menu.actor);
                Main.panel.menuManager.addMenu(this.menu);
            }
            return;
        }
        if (this.pin.checked)
            this.handle.visible = this.grid.reactive = true;
        this.search.text = '';
        this.options.hide();
        this.overview.show();
        this.scroll.vadjustment?.set_value(0);
        this.setMonitoring(true);
    }

    private setMonitoring(active: boolean) {
        this.onMonitoring(active);
        this.processes = [];
        if (!active) {
            if (this.page)
                this.showCard();
            this.model.reset();
            this.monitor?.stop();
            this.monitor = null;
            return;
        }
        this.fanHistory.length = 0;
        this.confirm(null);
        this.showTotals();
        this.updateDevices({});
        this.poll(true);
    }

    async poll(force = false) {
        const {key, connection} = this.model;
        const page = connection ? 'connection' : key ?? '';
        const version = this.version;
        const needsWorker = this.enabled.length || connection || key === 'cpu' || key === 'memory';
        if (!this.menu.isOpen || !this.overview.visible || !needsWorker || (this.failed && !force))
            return;
        let monitor;
        try {
            this.monitor ??= new Monitor(this.enabled);
            monitor = this.monitor;
            const sample = await monitor.sample(page);
            if (!sample || monitor !== this.monitor || version !== this.version)
                return;
            this.failed = false;
            this.updateDevices(sample);
            this.cpuName.text = sample.cpuName ?? '';
            this.model.devices(GLib.get_monotonic_time() / 1e6, {...sample,
                fans: sample.rpm == null ? [] : [sample.rpm]}, sample.processes ?? []);
            this.page?.refresh();
            if (sample.processes) {
                this.processes = identify(sample.processes);
                this.render();
            }
        } catch (error) {
            if (monitor && monitor !== this.monitor)
                return;
            this.failed = true;
            this.monitor?.stop();
            this.monitor = null;
            this.processes = [];
            this.confirm(null);
            this.empty.text = '采样失败，请重新展开面板';
            console.error(error);
        }
    }

    recordTotals(time: number, disks: DiskCounters | undefined, gpu: Reading) {
        this.model.recordTotals(time, disks, gpu);
        if (this.menu.isOpen && this.overview.visible)
            this.showTotals();
    }

    private showTotals() {
        if (this.visible.gpu) {
            this.gpu.value.text = (this.model.gpuBusy ?? '–') + '%';
            this.gpu.refresh();
        }
        if (this.visible.disk) {
            const disk = this.model.disk;
            this.disk.value.text = disk ? formatRate(disk.read + disk.write) : '– MB/s';
            this.disk.refresh();
        }
    }

    updateDevices({gpu = {}, rpm, fan, free}: DeviceSample) {
        if (this.visible.gpu) {
            [, this.vram.text, this.gpuTemp.text, this.gpuPower.text] = formatGpu(gpu);
        }
        if (this.visible.fan) {
            this.fan.value.text = `${rpm ?? '–'} RPM`;
            this.channel.text = fan ? `主板风扇 ${fan}` : '主板风扇';
            if (rpm != null)
                addPoint(this.fanHistory, GLib.get_monotonic_time() / 1e6, {rpm});
            this.fan.refresh();
        }
        if (this.visible.disk)
            this.free.text = `可用 ${formatBytes(free)}`;
    }

    recordUsage(sample: Usage) {
        this.model.recordUsage(sample, this.visible);
    }

    update(sample: Usage, temperature?: Reading, watts?: Reading, mhz?: Reading) {
        const {cpu, memory, network, rates} = sample;
        if (this.visible.cpu) {
            [this.cpu.value.text, this.cpuDetail.text] = formatCpu(cpu?.busy, temperature, watts, mhz);
            this.cpu.refresh();
        }
        if (this.visible.memory) {
            this.used = memory?.percent ?? 0;
            this.memory.value.text = `${memory?.percent ?? '–'}%`;
            this.bytes.text = formatMemory(memory);
            this.memory.refresh();
        }
        if (this.visible.network && network && rates) {
            this.network.value.text = networkName(network);
            this.up.text = `↑ ${formatRate(rates.up)}`;
            this.down.text = `↓ ${formatRate(rates.down)}`;
            this.network.refresh();
        }
        this.model.cpuText = this.cpuDetail.text;
        this.page?.refresh();
    }
}
