import Cairo from 'cairo';
import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Shell from 'gi://Shell';
import St from 'gi://St';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';

import {Monitor, terminate, type DeviceSample, type LinuxProcess} from './monitor.ts';
import {chartMotion} from './linux.ts';
import {
    addPoint, cardKeys, chartReader, type Plot, sectionKeys, COLORS, formatBytes, formatCpu, formatGpu, formatMemory, formatRate, INTERVALS,
    PANEL, preferences, processDisplay, SECTIONS, topProcesses, WORKER_SECTIONS,
} from '../../shared/stats.ts';

import type {
    Card, Charts, History, Network, Preferences, Reading, Section, Sort, Usage,
} from '../../shared/types.ts';

type Paint = (cr: Cairo.Context, width: number, height: number) => void;
type Tile = ReturnType<typeof card>;
type AppProcess = LinuxProcess & {app?: Shell.App; title: string; icon: string};
type Choice = 'interval' | 'statusTheme';

// Shell 51 用选项对象控制过渡，并允许传 null 解除锚定。@girs 仍声明为旧签名。
type PanelMenu = PopupMenu.PopupMenu & {
    open(options: {animate: boolean}): void;
    close(options: {animate: boolean}): void;
    actor: {setPosition(anchor: null, alignment: number): void};
};

const CENTER = Clutter.ActorAlign.CENTER;
const END = Clutter.ActorAlign.END;
const MUTED = `color: ${COLORS.muted}; font-size: 11px;`;
const BOLD = 'font-weight: bold;';
const CARD = `background-color: ${COLORS.card}; border: 1px solid ${COLORS.cardBorder}; ` +
    'border-radius: 10px; padding: 6px 8px; spacing: 3px;';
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

function box(parent: Clutter.Actor, style = '', vertical = false) {
    return add(parent, new St.BoxLayout({
        orientation: vertical ? Clutter.Orientation.VERTICAL : Clutter.Orientation.HORIZONTAL,
        style,
    }));
}

function label(parent: Clutter.Actor, text: string, style = '') {
    return add(parent, new St.Label({text, style, y_align: CENTER}));
}

function field(parent: Clutter.Actor, width: number) {
    const value = new St.Label({x_expand: true, x_align: END, y_align: CENTER, style: MUTED});
    add(parent, new St.Bin({child: value, x_expand: false, style: `font-size: 11px; min-width: ${width}em;`}));
    return value;
}

function icon(name: string, size: number) {
    return new St.Icon({icon_name: name, icon_size: size, y_align: CENTER, style: `color: ${COLORS.icon};`});
}

function button(parent: Clutter.Actor, text: string, action: () => void, symbol?: string) {
    const control = add(parent, new St.Button({
        accessible_name: text, can_focus: true, y_align: CENTER,
        child: symbol ? icon(symbol, 15) : new St.Label({text}),
    }));
    const style = symbol ? 'width: 26px; height: 26px;' : 'padding: 3px 7px; font-size: 11px;';
    const paint = () => {
        const selected = control.hover || control.has_key_focus();
        control.style = style + 'border-radius: 6px; background-color: ' +
            (control.checked ? `${COLORS.active}; color: ${COLORS.selected};` :
                selected ? `${COLORS.hover};` : `${COLORS.control};`);
    };
    for (const signal of ['notify::hover', 'notify::checked', 'key-focus-in', 'key-focus-out'] as const)
        control.connect(signal, paint);
    paint();
    control.connect('clicked', action);
    return control;
}

function divider(parent: Clutter.Actor) {
    return add(parent, new St.Widget({style: `height: 1px; background-color: ${COLORS.divider};`}));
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

function color(cr: Cairo.Context, hex: string, opacity = 1) {
    const n = Number.parseInt(hex.slice(1), 16);
    cr.setSourceRGBA((n >> 16) / 255, ((n >> 8) & 255) / 255, (n & 255) / 255, opacity);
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

function plot(cr: Cairo.Context, width: number, height: number, {base, lines}: Plot, t: number, shift: number) {
    const y = (value: number) => 1 + value * (height - 2);
    color(cr, '#ffffff', 0.12);
    cr.rectangle(0, y(base), width, 1);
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
        cr.setLineWidth(1.6);
        color(cr, tint);
        cr.strokePreserve();
        cr.lineTo(width, y(base));
        cr.lineTo(start, y(base));
        color(cr, tint, opacity);
        cr.fill();
    }
}

function meter(cr: Cairo.Context, width: number, height: number, percent: number, tint: string) {
    const r = height / 2;
    cr.setLineWidth(height);
    cr.setLineCap(Cairo.LineCap.ROUND);
    color(cr, '#ffffff', 0.16);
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

function sectionIcon(key: Card) {
    const file = ICONS.get_child(`${key}.svg`);
    return new St.Icon({gicon: new Gio.FileIcon({file}), icon_size: 15, y_align: CENTER});
}

function card(parent: Clutter.Actor, key: Card, read: () => Plot | number) {
    const tile = box(parent, CARD, true);
    tile.x_expand = true;
    const heading = box(tile, 'spacing: 5px;');
    add(heading, sectionIcon(key));
    label(heading, SECTIONS[key], BOLD + 'font-size: 13px;').x_expand = true;
    const value = label(heading, '–', BOLD + 'font-size: 14px;');
    let target = read();
    let from = 0, progress = 1, shift = 0;
    const percent = () => typeof target === 'number' ? from + (target - from) * progress : 0;
    const viewport = add(tile, new St.Widget({clip_to_allocation: true, layout_manager: new Clutter.BinLayout()}));
    const area = drawing(viewport, typeof target === 'number' ? 8 : 18, (cr, w, h) => {
        if (typeof target === 'number')
            meter(cr, w, h, percent(), key === 'gpu' ? COLORS.gpu : COLORS.memory);
        else
            plot(cr, w, h, target, progress, shift);
    });
    if (typeof target === 'number')
        viewport.style = 'margin: 5px 0;';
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
    return {tile, value, refresh, footer};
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
        return {...row, app, title, icon: known?.[1] ?? 'application-x-executable-symbolic'};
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
        this.actor = add(parent, new St.Widget({layout_manager: new Clutter.BinLayout(),
            style: `height: ${ROW_HEIGHT}px;`}));
        this.fill = add(this.actor, new St.Widget({x_expand: true, y_expand: true, scale_x: 0,
            style: `background-color: ${COLORS.fill}; border-radius: 4px;`}));
        const line = box(this.actor, 'spacing: 7px; padding: 0 2px 0 7px;');
        line.x_expand = line.y_expand = true;
        this.icon = add(line, new St.Bin({y_align: CENTER, style: 'width: 19px;'}));
        const names = box(line, '', true);
        names.x_expand = true;
        names.y_align = CENTER;
        this.title = label(names, '', BOLD + 'font-size: 12px;');
        this.pid = label(names, '', `font-size: 10px; color: ${COLORS.pid};`);
        this.value = label(line, '', BOLD + 'font-size: 13px;');
        this.end = button(line, '结束', () => request(this.row));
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
            const app = row.app ?? Shell.AppSystem.get_default().lookup_app(row.icon + '.desktop');
            this.icon.child = app?.create_icon_texture(18) ?? icon(row.icon, 18);
        }
        if (row.canEnd !== this.row?.canEnd || row.pid !== this.row?.pid || row.title !== this.row?.title) {
            this.end.reactive = this.end.can_focus = row.canEnd;
            this.end.opacity = row.canEnd ? 255 : 85;
            this.end.accessible_name = row.canEnd ? `结束 ${row.title} ${row.pid}` : '受保护的进程';
        }
        const {value, width} = processDisplay(row, sort, max);
        if (this.value.text !== value)
            this.value.text = value;
        if (width !== this.width) {
            this.width = width;
            transform(this.fill, width / CONTENT_WIDTH, 0, !!this.row && canAnimate(this.fill));
        }
        this.row = row;
    }
}

export class Dashboard {
    readonly prefs = loadPreferences();
    readonly visible = this.prefs.visible;
    private menu: PanelMenu;
    private onChange: (key: Section | Choice) => void;
    private sort: Sort = 'cpu';
    private processes: AppProcess[] = [];
    private diskHistory: Charts['disk'] = [];
    private fanHistory: Charts['fan'] = [];
    private enabled: Section[] = [];
    private monitor: Monitor | null = null;
    private failed = false;
    private pending: AppProcess | null = null;
    private repositionId = 0;
    private used = 0;
    private gpuBusy = 0;
    private switches = new Map<Section, St.Button>();
    private handle: St.Bin;
    private scroll: St.ScrollView;
    private overview: St.BoxLayout;
    private gridDivider: St.Widget;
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
    private title!: St.Label;
    private cpuDetail!: St.Label;
    private bytes!: St.Label;
    private up!: St.Label;
    private down!: St.Label;
    private free!: St.Label;
    private vram!: St.Label;
    private gpuTemp!: St.Label;
    private gpuPower!: St.Label;
    private channel!: St.Label;
    private count!: St.Label;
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
        menu.box.style = 'padding: 5px 11px;';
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
        this.gridDivider = divider(root);
        this.cards(root, history);
        this.setupDrag();
        this.listSection = box(root, 'spacing: 8px;', true);
        divider(this.listSection);
        this.list(this.listSection);
        this.noItems = label(root, '在设置中选择要显示的项目', MUTED);
        divider(root);
        this.footer(root);
        this.layout();
    }

    toolbar(root: St.BoxLayout) {
        const tools = box(root, 'spacing: 6px;');
        this.title = label(tools, '系统监控', BOLD + 'font-size: 14px;');
        this.title.x_expand = true;
        this.search = add(tools, new St.Entry({hint_text: '搜索进程或 PID', x_expand: true,
            can_focus: true, style: 'height: 26px; padding: 0 8px; border-radius: 7px; ' +
                `background-color: ${COLORS.control}; color: white; font-size: 12px;`}));
        this.search.set_primary_icon(icon('system-search-symbolic', 14));
        this.search.clutter_text.connect('text-changed', () => this.confirm(null));
        this.pin = button(tools, '固定面板', () => this.togglePin(), 'view-pin-symbolic');
        this.settings = button(tools, '监控设置', () => this.showSettings(true), 'preferences-system-symbolic');
    }

    settingsPage(pages: St.BoxLayout) {
        this.options = box(pages, 'spacing: 8px;', true);
        this.options.hide();
        const header = box(this.options);
        this.back = button(header, '返回监控', () => this.showSettings(false), 'go-previous-symbolic');
        const title = label(header, '监控设置', BOLD + 'font-size: 14px;');
        title.x_expand = true;
        title.x_align = CENTER;
        add(header, new St.Widget({style: 'width: 26px;'}));
        divider(this.options);
        label(this.options, '显示项目', MUTED);
        const switches = box(this.options, CARD + 'padding: 0 12px; spacing: 0;', true);
        for (const key of sectionKeys) {
            const name = SECTIONS[key];
            if (key !== 'cpu')
                divider(switches);
            const row = new St.BoxLayout({x_expand: true, style: 'spacing: 10px;'});
            add(row, key === 'processes' ? icon('view-list-symbolic', 15) : sectionIcon(key));
            label(row, name, 'font-size: 13px;').x_expand = true;
            const knob = new St.Widget({style: 'width: 16px; height: 16px; border-radius: 8px; background-color: white;',
                y_align: CENTER});
            const track = add(row, new St.Bin({child: knob, y_align: CENTER}));
            const control = add(switches, new St.Button({accessible_name: name, child: row, can_focus: true,
                x_expand: true}));
            const paint = () => {
                control.style = `height: ${PANEL.settingHeight - 1}px; border-radius: 6px;` +
                    (control.hover || control.has_key_focus() ? `background-color: ${COLORS.control};` : '');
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
        label(this.options, '采样', MUTED);
        this.choiceRow('进程与设备刷新间隔', 'interval', INTERVALS.map(seconds => [seconds, `${seconds} 秒`]));
        label(this.options, '通用', MUTED);
        this.choiceRow('状态栏主题', 'statusTheme', [['dark', '深底'], ['white', '浅底']]);
    }

    choiceRow<K extends Choice>(title: string, key: K, options: [Preferences[K], string][]) {
        const row = box(this.options, CARD + 'padding: 12px; spacing: 6px;');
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
        this.grid.visible = this.gridDivider.visible = count > 0;
        this.noItems.visible = count === 0 && !this.visible.processes;
        this.title.visible = !this.visible.processes;
        this.search.visible = this.listSection.visible = this.visible.processes;
        this.enabled = WORKER_SECTIONS.filter(key => this.visible[key]);
    }

    toggle(key: Section) {
        this.visible[key] = !this.visible[key];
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
        for (const target of [this.handle, this.grid]) {
            const pan = new Clutter.PanGesture();
            pan.set_required_button(Clutter.BUTTON_PRIMARY);
            pan.set_begin_threshold(0);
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
        this.cpuDetail = label(this.cpu.footer, '', MUTED);
        this.cpuDetail.x_expand = true;
        this.cpuDetail.x_align = CENTER;
        this.memory = card(top, 'memory', () => this.used);
        this.bytes = label(this.memory.footer, '– / – GiB', MUTED);

        const middle = pair();
        this.network = card(middle, 'network', plotter('network', history.network));
        this.network.value.style = 'font-size: 12px;';
        this.up = label(this.network.footer, '↑ –', MUTED + `color: ${COLORS.up};`);
        this.up.x_expand = true;
        this.down = label(this.network.footer, '↓ –', MUTED + `color: ${COLORS.down};`);
        this.disk = card(middle, 'disk',
            plotter('disk', this.diskHistory));
        this.free = label(this.disk.footer, '可用 –', MUTED);

        const bottom = pair();
        this.gpu = card(bottom, 'gpu', () => this.gpuBusy);
        this.vram = field(this.gpu.footer, 4.2);
        label(this.gpu.footer, '  · ', MUTED);
        this.gpuTemp = field(this.gpu.footer, 3.1);
        label(this.gpu.footer, '  · ', MUTED);
        this.gpuPower = field(this.gpu.footer, 3.2);
        this.fan = card(bottom, 'fan', plotter('fan', this.fanHistory));
        this.channel = label(this.fan.footer, '主板风扇', MUTED);
        this.lines = [top, middle, bottom];
        this.hidden = box(grid);
        this.hidden.hide();
    }

    list(root: St.BoxLayout) {
        const header = box(root, 'spacing: 9px;');
        label(header, '进程', BOLD + 'font-size: 14px;');
        this.count = label(header, '–', MUTED);
        this.count.x_expand = true;
        const tabs = box(header, 'spacing: 3px;');
        this.cpuTab = button(tabs, 'CPU ↓', () => this.changeSort('cpu'));
        this.ramTab = button(tabs, '内存', () => this.changeSort('rss'));
        this.cpuTab.checked = true;
        const height = ROWS * ROW_HEIGHT + (ROWS - 1) * ROW_GAP;
        const list = box(root, `spacing: ${ROW_GAP}px; min-height: ${height}px;`, true);
        this.empty = label(list, '正在读取进程…', MUTED);
        this.empty.x_align = CENTER;
        this.rows = Array.from({length: ROWS}, () => new ProcessRow(list, row => this.confirm(row)));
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
        this.status = label(footer, '', MUTED);
        this.status.x_expand = true;
        this.cancel = button(footer, '取消', () => this.confirm(null));
        this.accept = button(footer, '确认结束', () => this.endProcess());
        this.accept.style += `color: ${COLORS.warning};`;
        this.launch = add(footer, new St.Button({label: '系统监视器 ↗', can_focus: true,
            y_align: CENTER, style: `color: ${COLORS.link}; font-weight: bold; font-size: 12px;`}));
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
        const top = topProcesses(this.processes, this.search.text, this.sort, ROWS);
        this.count.text = this.processes.length.toString();
        this.empty.visible = !top.length;
        this.empty.text = this.processes.length ? '没有匹配的进程' : '正在读取进程…';
        this.status.text = this.visible.processes ? `显示前 ${top.length} 项` : '';
        const max = top[0]?.[this.sort] || 1;
        this.rows.forEach((row, i) => row.show(top[i], this.sort, max));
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
        // PanelMenu.Button 每次展开都会重设最大高度，在它之后设置实色背景。
        this.menu.actor.style += `-arrow-background-color: ${COLORS.background}; -arrow-border-color: ${COLORS.border};`;
        if (this.pin.checked) {
            this.handle.visible = this.grid.reactive = true;
            this.menu.actor.style += '-arrow-rise: 0px;';
        }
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
            this.monitor?.stop();
            this.monitor = null;
            return;
        }
        this.diskHistory.length = this.fanHistory.length = 0;
        this.confirm(null);
        this.updateDevices({gpu: {}});
        this.poll(true);
    }

    async poll(force = false) {
        if (!this.menu.isOpen || !this.overview.visible || !this.enabled.length || (this.failed && !force))
            return;
        let monitor;
        try {
            this.monitor ??= new Monitor(this.enabled);
            monitor = this.monitor;
            const sample = await monitor.sample(force ? 0 : this.prefs.interval - 0.05);
            if (!sample || monitor !== this.monitor)
                return;
            this.failed = false;
            this.updateDevices(sample);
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

    updateDevices({gpu = {}, rpm, fan, disk, free}: DeviceSample) {
        if (this.visible.gpu) {
            this.gpuBusy = gpu.busy ?? 0;
            [this.gpu.value.text, this.vram.text, this.gpuTemp.text, this.gpuPower.text] = formatGpu(gpu);
            this.gpu.refresh();
        }
        if (this.visible.fan) {
            this.fan.value.text = `${rpm ?? '–'} RPM`;
            this.channel.text = fan ? `主板风扇 ${fan}` : '主板风扇';
            if (rpm != null)
                addPoint(this.fanHistory, GLib.get_monotonic_time() / 1e6, {rpm});
            this.fan.refresh();
        }
        if (this.visible.disk) {
            this.free.text = `可用 ${formatBytes(free)}`;
            this.disk.value.text = disk ? formatRate(disk.read + disk.write) : '– MB/s';
            if (disk) {
                const time = GLib.get_monotonic_time() / 1e6;
                addPoint(this.diskHistory, time, disk);
            }
            this.disk.refresh();
        }
    }

    update({cpu, memory, network, rates}: Usage, temperature?: Reading, watts?: Reading, mhz?: Reading) {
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
    }
}
