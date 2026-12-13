import Cairo from 'cairo';
import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Shell from 'gi://Shell';
import St from 'gi://St';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';

import {Monitor, terminate} from './monitor.js';
import {
    addPoint, chart, COLORS, formatBytes, formatCpu, formatGpu, formatMemory, formatRate, INTERVALS,
    PANEL, preferences, processDisplay, SECTIONS, topProcesses, WORKER_SECTIONS,
} from './stats.js';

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

const ICONS = Gio.File.new_for_uri(import.meta.url).get_parent().get_child('icons');

function add(parent, child) {
    parent.add_child(child);
    return child;
}

function box(parent, style = '', vertical = false) {
    return add(parent, new St.BoxLayout({
        orientation: vertical ? Clutter.Orientation.VERTICAL : Clutter.Orientation.HORIZONTAL,
        style,
    }));
}

function label(parent, text, style = '') {
    return add(parent, new St.Label({text, style, y_align: CENTER}));
}

function field(parent, width) {
    const value = new St.Label({x_expand: true, x_align: END, y_align: CENTER, style: MUTED});
    add(parent, new St.Bin({child: value, x_expand: false, style: `font-size: 11px; min-width: ${width}em;`}));
    return value;
}

function icon(name, size) {
    return new St.Icon({icon_name: name, icon_size: size, y_align: CENTER, style: `color: ${COLORS.icon};`});
}

function button(parent, text, action, symbol = null) {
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
    for (const signal of ['notify::hover', 'notify::checked', 'key-focus-in', 'key-focus-out'])
        control.connect(signal, paint);
    paint();
    control.connect('clicked', action);
    return control;
}

function divider(parent) {
    return add(parent, new St.Widget({style: `height: 1px; background-color: ${COLORS.divider};`}));
}

function drawing(parent, height, paint) {
    const area = add(parent, new St.DrawingArea({style: `height: ${height}px;`}));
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

function color(cr, hex, opacity = 1) {
    const n = Number.parseInt(hex.slice(1), 16);
    cr.setSourceRGBA((n >> 16) / 255, ((n >> 8) & 255) / 255, (n & 255) / 255, opacity);
}

function plot(cr, width, height, samples, kind) {
    const {base, lines} = chart(kind, samples);
    const y = value => 1 + value * (height - 2);
    color(cr, '#ffffff', 0.12);
    cr.rectangle(0, y(base), width, 1);
    cr.fill();
    for (const {color: tint, opacity, points} of lines) {
        const start = width * points[0][0];
        cr.moveTo(start, y(points[0][1]));
        for (let i = 1; i < points.length; i++)
            cr.lineTo(width * points[i][0], y(points[i][1]));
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

function meter(cr, width, height, percent, tint) {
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

function sectionIcon(key) {
    const file = ICONS.get_child(`${key}.svg`);
    return new St.Icon({gicon: new Gio.FileIcon({file}), icon_size: 15, y_align: CENTER});
}

function card(parent, key, paint, bar = false) {
    const tile = box(parent, CARD, true);
    tile.x_expand = true;
    const heading = box(tile, 'spacing: 5px;');
    add(heading, sectionIcon(key));
    label(heading, SECTIONS[key], BOLD + 'font-size: 13px;').x_expand = true;
    const value = label(heading, '–', BOLD + 'font-size: 14px;');
    const chart = drawing(tile, bar ? 8 : 18, paint);
    if (bar)
        chart.style += 'margin: 5px 0;';
    const footer = box(tile, 'spacing: 0;');
    return {tile, value, chart, footer};
}

function networkName(network) {
    const names = [...network.keys()].map(name =>
        name.startsWith('wl') ? 'Wi-Fi' : /^(en|eth)/.test(name) ? '以太网' : name);
    return [...new Set(names)].join(' · ') || '未连接';
}

const APP_NAMES = {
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

function identify(rows) {
    const apps = new Map();
    for (const app of Shell.AppSystem.get_default().get_running()) {
        for (const pid of app.get_pids())
            apps.set(pid, app);
    }
    for (const row of rows) {
        const key = row.name.toLowerCase().replace(/[0-9.]+$/, '');
        const known = Object.hasOwn(APP_NAMES, key) ? APP_NAMES[key] : null;
        row.app = apps.get(row.pid);
        row.title = row.app?.get_name() ?? known?.[0] ?? row.name;
        row.icon = known?.[1] ?? 'application-x-executable-symbolic';
    }
}

class ProcessRow {
    constructor(parent, request) {
        this.actor = add(parent, new St.Widget({layout_manager: new Clutter.BinLayout(),
            style: `height: ${ROW_HEIGHT}px;`}));
        this.fill = add(this.actor, new St.Widget({x_expand: true, x_align: Clutter.ActorAlign.START,
            y_expand: true}));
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

    show(row, sort, max) {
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
        this.row = row;
        this.end.reactive = this.end.can_focus = row.canEnd;
        this.end.opacity = row.canEnd ? 255 : 85;
        this.end.accessible_name = row.canEnd ? `结束 ${row.title} ${row.pid}` : '受保护的进程';
        const {value, width} = processDisplay(row, sort, max);
        this.value.text = value;
        this.fill.style = `width: ${width}px; background-color: ${COLORS.fill}; border-radius: 4px;`;
    }
}

export class Dashboard {
    constructor(menu, history, onChange) {
        this.menu = menu;
        this.onChange = onChange;
        this.sort = 'cpu';
        this.prefs = loadPreferences();
        this.visible = this.prefs.visible;
        this.processes = [];
        this.diskHistory = [];
        this.fanHistory = [];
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

    toolbar(root) {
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

    settingsPage(pages) {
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
        this.switches = {};
        for (const [key, name] of Object.entries(SECTIONS)) {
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
            for (const signal of ['notify::hover', 'notify::checked', 'key-focus-in', 'key-focus-out'])
                control.connect(signal, paint);
            control.checked = this.visible[key];
            paint();
            this.switches[key] = control;
        }
        label(this.options, '采样', MUTED);
        this.choiceRow('进程与设备刷新间隔', 'interval', INTERVALS.map(seconds => [seconds, `${seconds} 秒`]));
        label(this.options, '通用', MUTED);
        this.choiceRow('状态栏主题', 'statusTheme', [['dark', '深底'], ['white', '浅底']]);
    }

    choiceRow(title, key, options) {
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

    showSettings(show) {
        this.confirm(null);
        if (show) {
            const scale = St.ThemeContext.get_for_stage(global.stage).scale_factor;
            this.options.style = `spacing: 8px; min-height: ${Math.round(this.overview.height / scale)}px;`;
        }
        this.overview.visible = !show;
        this.options.visible = show;
        this.scroll.vadjustment?.set_value(0);
        (show ? this.back : this.settings).grab_key_focus();
    }

    save() {
        try {
            GLib.file_set_contents(PREFS, JSON.stringify(this.prefs));
        } catch (error) {
            Main.notify('无法保存面板设置', error.message);
        }
    }

    layout() {
        const cards = Object.keys(SECTIONS).filter(key => key !== 'processes');
        let count = 0;
        for (const key of cards) {
            const tile = this[key].tile;
            const line = this.visible[key] ? this.lines[Math.floor(count++ / 2)] : this.hidden;
            tile.get_parent().remove_child(tile);
            line.add_child(tile);
        }
        this.lines.forEach((line, i) => line.visible = i * 2 < count);
        this.grid.visible = this.gridDivider.visible = count > 0;
        this.noItems.visible = count === 0 && !this.visible.processes;
        this.title.visible = !this.visible.processes;
        this.search.visible = this.listSection.visible = this.visible.processes;
        this.enabled = WORKER_SECTIONS.filter(key => this.visible[key]);
    }

    toggle(key) {
        this.visible[key] = !this.visible[key];
        this.switches[key].checked = this.visible[key];
        this.layout();
        this.save();
        this.onChange(key);
        if (key === 'processes') {
            this.processes = [];
            this.search.text = '';
            this.confirm(null);
        }
        if (key === 'disk')
            this.diskHistory.length = 0;
        if (key === 'fan')
            this.fanHistory.length = 0;
        if (WORKER_SECTIONS.includes(key)) {
            this.monitor?.stop();
            this.monitor = null;
            this.poll(true);
        }
    }

    setupDrag() {
        const {actor} = this.menu;
        for (const target of [this.handle, this.grid]) {
            const pan = new Clutter.PanGesture();
            pan.set_required_button(Clutter.BUTTON_PRIMARY);
            pan.set_begin_threshold(0);
            let startX, startY;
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

    movePanel(x, y, monitor) {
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

    cards(root, history) {
        const grid = this.grid = box(root, `spacing: ${PANEL.cardGap}px;`, true);
        const pair = () => {
            const line = box(grid, `spacing: ${PANEL.columnGap}px;`);
            line.layout_manager.homogeneous = true;
            return line;
        };
        const plotter = (kind, samples) =>
            (cr, w, h) => plot(cr, w, h, samples, kind);
        const top = pair();
        this.cpu = card(top, 'cpu', plotter('cpu', history.cpu));
        this.temperature = field(this.cpu.footer, 3.2);
        label(this.cpu.footer, '  · ', MUTED);
        this.power = field(this.cpu.footer, 4.1);
        this.memory = card(top, 'memory',
            (cr, w, h) => meter(cr, w, h, this.used, COLORS.memory), true);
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
        this.gpu = card(bottom, 'gpu',
            (cr, w, h) => meter(cr, w, h, this.gpuBusy, COLORS.gpu), true);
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

    list(root) {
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

    changeSort(sort) {
        this.sort = sort;
        this.cpuTab.checked = sort === 'cpu';
        this.cpuTab.child.text = this.cpuTab.checked ? 'CPU ↓' : 'CPU';
        this.ramTab.checked = sort === 'rss';
        this.ramTab.child.text = this.ramTab.checked ? '内存 ↓' : '内存';
        this.confirm(null);
    }

    footer(root) {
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

    confirm(row) {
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
            Main.notify('无法结束进程', `${row.title}（${row.pid}） · ${error.message}`);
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

    setOpen(open) {
        if (!open) {
            this.monitor?.stop();
            this.monitor = null;
            this.pending = null;
            this.processes = [];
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
        this.processes = [];
        // PanelMenu.Button 每次展开都会重设最大高度，在它之后设置实色背景。
        this.menu.actor.style += `-arrow-background-color: ${COLORS.background}; -arrow-border-color: ${COLORS.border};`;
        if (this.pin.checked) {
            this.handle.visible = this.grid.reactive = true;
            this.menu.actor.style += '-arrow-rise: 0px;';
        }
        this.diskHistory.length = this.fanHistory.length = 0;
        this.search.text = '';
        this.options.hide();
        this.overview.show();
        this.scroll.vadjustment?.set_value(0);
        this.confirm(null);
        this.updateDevices({gpu: {}});
        this.poll(true);
    }

    async poll(force = false) {
        if (!this.menu.isOpen || !this.enabled.length || (this.failed && !force))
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
                this.processes = sample.processes;
                identify(this.processes);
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

    updateDevices({gpu = {}, rpm, fan, disk, free}) {
        if (this.visible.gpu) {
            this.gpuBusy = gpu.busy ?? 0;
            [this.gpu.value.text, this.vram.text, this.gpuTemp.text, this.gpuPower.text] = formatGpu(gpu);
            this.gpu.chart.queue_repaint();
        }
        if (this.visible.fan) {
            this.fan.value.text = `${rpm ?? '–'} RPM`;
            this.channel.text = fan ? `主板风扇 ${fan}` : '主板风扇';
            if (rpm != null) {
                this.fanHistory.push({rpm});
                if (this.fanHistory.length > 60)
                    this.fanHistory.shift();
            }
            this.fan.chart.queue_repaint();
        }
        if (this.visible.disk) {
            this.free.text = `可用 ${formatBytes(free)}`;
            this.disk.value.text = disk ? formatRate(disk.read + disk.write) : '– MB/s';
            if (disk) {
                const time = GLib.get_monotonic_time() / 1e6;
                addPoint(this.diskHistory, time, disk);
            }
            this.disk.chart.queue_repaint();
        }
    }

    update({cpu, memory, network, rates}, temperature, watts) {
        if (this.visible.cpu) {
            [this.temperature.text, this.power.text, this.cpu.value.text] = formatCpu(cpu?.busy, temperature, watts);
            this.cpu.chart.queue_repaint();
        }
        if (this.visible.memory) {
            this.used = memory?.percent ?? 0;
            this.memory.value.text = `${memory?.percent ?? '–'}%`;
            this.bytes.text = formatMemory(memory);
            this.memory.chart.queue_repaint();
        }
        if (this.visible.network && network && rates) {
            this.network.value.text = networkName(network);
            this.up.text = `↑ ${formatRate(rates.up)}`;
            this.down.text = `↓ ${formatRate(rates.down)}`;
            this.network.chart.queue_repaint();
        }
    }
}
