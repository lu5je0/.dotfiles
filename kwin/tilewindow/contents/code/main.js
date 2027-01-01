// Built-in fallback layout; sizes in wm/layout.jsonc take precedence
const layoutConfig = {
    "default": {
        "center_i": function(sw, sh) {
            const w = Math.round(sw * 11 / 16);
            const h = sh - 120;
            return { width: w, height: h, x: Math.round((sw - w) / 2), y: 23 };
        },
        "center_j": function(sw, sh) {
            const w = Math.round(sw * 3 / 5);
            const h = Math.round(sh * 17 / 20);
            return { width: w, height: h, x: Math.round((sw - w) / 2), y: Math.round((sh - h) / 2) };
        },
    },
    "kitty": {
        "center_i": function(sw, sh) {
            const w = 1726;
            const h = 1144;
            return { width: w, height: h, x: Math.round((sw - w) / 2), y: Math.round((sh - h) / 2) };
        },
        "center_j": function(sw, sh) {
            const w = 1113;
            const h = 945;
            return { width: w, height: h, x: Math.round((sw - w) / 2), y: Math.round((sh - h) / 2) };
        },
    },
};

// kwin 脚本无文件 IO；wm/layout.jsonc 由 reload.sh 同步进 kwinrc [Script-tilewindow]，
// 这里通过 readConfig 读整段 JSON 字符串再解析
function loadFileConfig() {
    const raw = readConfig("wm_layout_json", "");
    if (!raw)
        return null;
    try {
        return JSON.parse(raw);
    } catch (e) {
        console.log("TileWindow: failed to parse wm_layout_json: " + e);
        return null;
    }
}

// 单格尺寸可以是小数，按整行整列算完后再向上取整。
function resolveGridSize(entry, grid) {
    if (entry.cols == null && entry.rows == null)
        return entry;
    return {
        w: Math.ceil(grid.base_width + entry.cols * grid.width),
        h: Math.ceil(grid.base_height + entry.rows * grid.height),
        x: entry.x,
        y: entry.y,
    };
}

function resolveDim(spec, max) {
    if (typeof spec === "number")
        return Math.round(spec);
    const ratio = spec.ratio !== undefined ? spec.ratio : 1;
    const offset = spec.offset !== undefined ? spec.offset : 0;
    return Math.round(max * ratio + offset);
}

function alignPos(axis, spec, size, max) {
    const align = spec.align !== undefined ? spec.align : "center";
    const offset = spec.offset !== undefined ? spec.offset : 0;
    if (axis === "x") {
        if (align === "left") return offset;
        if (align === "right") return max - size - offset;
        return Math.round((max - size) / 2) + offset;
    }
    if (align === "top") return offset;
    if (align === "bottom") return max - size - offset;
    return Math.round((max - size) / 2) + offset;
}

// layout.jsonc 里 rules 先按 os 分类：rules[WM_OS] + rules.common（所有 os 共用的兜底）
const WM_OS = "linux";

// 取本机 os 的规则列表：rules[WM_OS] 在前、rules.common 在后；也兼容旧的扁平数组写法
function rulesFor(config) {
    const rules = config && config.rules;
    if (!rules)
        return [];
    if (Array.isArray(rules))
        return rules;
    return (rules[WM_OS] || []).concat(rules.common || []);
}

// wm/layout.jsonc: rules 从前往后，取第一条字段全匹配且提供该 mode 的规则
// 字段可为字符串或数组，缺省即通配
function matchField(spec, value, ignoreCase = false) {
    if (spec === undefined || spec === null)
        return true;
    const list = Array.isArray(spec) ? spec : [spec];
    if (!ignoreCase)
        return list.indexOf(value) !== -1;
    const lower = value.toLowerCase();
    return list.some(item => typeof item === "string" && item.toLowerCase() === lower);
}

// reload.sh 同步 layout.jsonc 时一并写入本机短主机名
function hostName() {
    return readConfig("wm_host_name", "");
}

function findEntry(config, wm, app, screen, host, mode) {
    const rules = rulesFor(config);
    for (let i = 0; i < rules.length; i++) {
        const rule = rules[i];
        if (!matchField(rule.wm, wm) || !matchField(rule.app, app, true) || !matchField(rule.screen, screen)
            || !matchField(rule.host, host))
            continue;
        if (rule.size && rule.size[mode])
            return resolveGridSize(rule.size[mode], rule.grid);
    }
    return null;
}

function getWorkArea(window) {
    return workspace.clientArea(KWin.MaximizeArea, window.output, workspace.currentDesktop);
}

function getProcessName(window) {
    return window.resourceClass || "";
}

function getCenterLayout(processName, position, sw, sh) {
    const entry = findEntry(loadFileConfig(), "kwin", processName, "default", hostName(), position);
    if (entry) {
        const w = resolveDim(entry.w, sw);
        const h = resolveDim(entry.h, sh);
        const x = entry.x != null ? alignPos("x", entry.x, w, sw) : Math.round((sw - w) / 2);
        const y = entry.y != null ? alignPos("y", entry.y, h, sh) : Math.round((sh - h) / 2);
        return { width: w, height: h, x: x, y: y };
    }

    // 内置兜底，与 wm/layout.jsonc 的全局 fallback 规则保持一致
    const appMap = layoutConfig[processName.toLowerCase()] || layoutConfig["default"];
    if (!appMap[position]) return null;
    return appMap[position](sw, sh);
}

function getSideRect(side, area) {
    const config = loadFileConfig();
    // 配置值是上限，夹到 workArea 内，否则会压到面板上
    const w = Math.min((config && config.side && config.side.width) || 1139, Math.floor(area.width / 2));
    const h = Math.min((config && config.side && config.side.height) || 1218, area.height);
    const halfWidth = area.width / 2;
    const x = (side === "left")
        ? area.x + Math.round((halfWidth - w) / 2)
        : area.x + Math.round(halfWidth) + Math.round((halfWidth - w) / 2);
    const y = area.y + Math.round((area.height - h) / 2);
    return { x: x, y: y, width: w, height: h };
}

function isWindowSnappedTo(window, side, area) {
    if (!window) return false;
    const r = getSideRect(side, area);
    const geo = window.frameGeometry;
    const tolerance = 16;
    return Math.abs(geo.x - r.x) <= tolerance && Math.abs(geo.width - r.width) <= tolerance;
}

function findOtherWindowOnSide(side, area, excludeWindow) {
    const clients = workspace.windowList();
    for (let i = 0; i < clients.length; i++) {
        const w = clients[i];
        if (w === excludeWindow) continue;
        if (w.minimized) continue;
        if (!w.normalWindow) continue;
        if (w.output !== excludeWindow.output) continue;
        if (isWindowSnappedTo(w, side, area)) return w;
    }
    return null;
}

function findFullscreenWindow(area, excludeWindow) {
    const waArea = area.width * area.height;
    if (waArea <= 0) return null;
    const clients = workspace.windowList();
    for (let i = 0; i < clients.length; i++) {
        const w = clients[i];
        if (w === excludeWindow) continue;
        if (w.minimized) continue;
        if (!w.normalWindow) continue;
        if (w.output !== excludeWindow.output) continue;
        if (!w.caption) continue;
        const geo = w.frameGeometry;
        if (geo.width <= 0 || geo.height <= 0) continue;
        const ox = Math.max(0, Math.min(area.x + area.width, geo.x + geo.width) - Math.max(area.x, geo.x));
        const oy = Math.max(0, Math.min(area.y + area.height, geo.y + geo.height) - Math.max(area.y, geo.y));
        if ((ox * oy) / waArea > 0.8) return w;
    }
    return null;
}

function findOtherWindowAtRect(rx, ry, rw, rh, excludeWindow) {
    if (rw <= 0 || rh <= 0) return null;
    const targetCx = rx + rw / 2;
    const targetCy = ry + rh / 2;
    const centerTolerance = 30;
    const clients = workspace.windowList();
    for (let i = 0; i < clients.length; i++) {
        const w = clients[i];
        if (w === excludeWindow) continue;
        if (w.minimized) continue;
        if (!w.normalWindow) continue;
        if (w.output !== excludeWindow.output) continue;
        if (w.fullScreen) continue;
        const area = workspace.clientArea(KWin.MaximizeArea, w.output, workspace.currentDesktop);
        const geo = w.frameGeometry;
        if (geo.width >= area.width && geo.height >= area.height) continue;
        if (geo.width <= 0 || geo.height <= 0) continue;
        const cx = geo.x + geo.width / 2;
        const cy = geo.y + geo.height / 2;
        if (Math.abs(cx - targetCx) <= centerTolerance && Math.abs(cy - targetCy) <= centerTolerance)
            return w;
    }
    return null;
}

function moveWindowTo(window, geo) {
    window.frameGeometry = {
        x: geo.x,
        y: geo.y,
        width: geo.width,
        height: geo.height
    };
}

function resizeWindow(position) {
    const client = workspace.activeWindow;
    if (!client || !client.normalWindow) return;

    const area = getWorkArea(client);
    const processName = getProcessName(client);

    let newX, newY, newWidth, newHeight;

    if (position === "left" || position === "right") {
        const r = getSideRect(position, area);
        newX = r.x;
        newY = r.y;
        newWidth = r.width;
        newHeight = r.height;
    } else if (position === "center_i" || position === "center_j") {
        const layout = getCenterLayout(processName, position, area.width, area.height);
        if (!layout) return;
        newX = area.x + layout.x;
        newY = area.y + layout.y;
        newWidth = layout.width;
        newHeight = layout.height;
    } else {
        return;
    }

    if (position === "center_i" || position === "center_j") {
        const offsetStep = 20;
        const maxShifts = 6;
        let shifts = 0;
        while (shifts < maxShifts && findOtherWindowAtRect(newX, newY, newWidth, newHeight, client)) {
            newX += offsetStep;
            shifts++;
        }
    }

    if (newY + newHeight > area.y + area.height)
        newY = area.y + area.height - newHeight;
    if (newX + newWidth > area.x + area.width)
        newX = area.x + area.width - newWidth;

    client.setMaximize(false, false);
    moveWindowTo(client, { x: newX, y: newY, width: newWidth, height: newHeight });
}

function snapWithSwap(side) {
    const client = workspace.activeWindow;
    if (!client || !client.normalWindow) return;

    const area = getWorkArea(client);
    const otherSide = (side === "left") ? "right" : "left";

    let occupier = findOtherWindowOnSide(side, area, client);
    if (!occupier)
        occupier = findFullscreenWindow(area, client);

    if (occupier) {
        const r = getSideRect(otherSide, area);
        occupier.setMaximize(false, false);
        moveWindowTo(occupier, r);
    }

    resizeWindow(side);
}

// Ctrl+Meta+H: snap left with swap
registerShortcut("TileWindow: Snap Left", "TileWindow: Snap Left", "Ctrl+Meta+H", function() {
    snapWithSwap("left");
});

// Ctrl+Meta+L: snap right with swap
registerShortcut("TileWindow: Snap Right", "TileWindow: Snap Right", "Ctrl+Meta+L", function() {
    snapWithSwap("right");
});

// Ctrl+Meta+I: center_i layout (large centered)
registerShortcut("TileWindow: Center I", "TileWindow: Center I", "Ctrl+Meta+I", function() {
    resizeWindow("center_i");
});

// Ctrl+Meta+J: center_j layout (medium centered)
registerShortcut("TileWindow: Center J", "TileWindow: Center J", "Ctrl+Meta+J", function() {
    resizeWindow("center_j");
});

// Ctrl+Meta+K: maximize
registerShortcut("TileWindow: Maximize", "TileWindow: Maximize", "Ctrl+Meta+K", function() {
    const client = workspace.activeWindow;
    if (!client || !client.normalWindow) return;
    client.setMaximize(true, true);
});

// Ctrl+Meta+T: toggle always on top
registerShortcut("TileWindow: Toggle Always On Top", "TileWindow: Toggle Always On Top", "Ctrl+Meta+T", function() {
    const client = workspace.activeWindow;
    if (!client || !client.normalWindow) return;
    client.keepAbove = !client.keepAbove;
});

// Ctrl+Meta+W: show window info (debug)
registerShortcut("TileWindow: Window Info", "TileWindow: Window Info", "Ctrl+Meta+W", function() {
    const client = workspace.activeWindow;
    if (!client) return;
    const geo = client.frameGeometry;
    const area = getWorkArea(client);
    console.log("TileWindow: X:" + geo.x + " Y:" + geo.y + " W:" + geo.width + " H:" + geo.height + " | " + client.resourceClass + " | Area:" + area.width + "x" + area.height);
});

// Alt+M: minimize active window
registerShortcut("TileWindow: Minimize", "TileWindow: Minimize", "Alt+M", function() {
    const client = workspace.activeWindow;
    if (!client || !client.normalWindow) return;
    client.minimized = true;
});

const minimizedOtherWindows = new Map();
registerShortcut("TileWindow: Minimize or Restore Other Windows", "TileWindow: Minimize or Restore Other Windows", "Ctrl+Meta+O", function() {
    const client = workspace.activeWindow;
    if (!client || !client.normalWindow || !client.output) return;

    const output = client.output;
    const desktop = workspace.currentDesktop;
    const activity = workspace.currentActivity;
    const key = JSON.stringify([desktop.id, activity, output.name]);
    const windows = workspace.windowList().filter(win => win !== client && win.normalWindow && win.output === output &&
        (win.onAllDesktops || win.desktops.includes(desktop)) && (!win.activities.length || win.activities.includes(activity)));
    const visible = windows.filter(win => !win.minimized);
    const snapshot = minimizedOtherWindows.get(key);

    if (!visible.length) {
        if (snapshot?.focus !== client) return;
        minimizedOtherWindows.delete(key);
        for (const [win, forget] of snapshot.windows) {
            forget();
            if (windows.includes(win) && win.minimized && !win.fullScreen)
                win.minimized = false;
        }
        return;
    }

    const pending = snapshot ?? {focus: client, windows: new Map()};
    for (const win of visible) {
        if (!win.minimizable || win.fullScreen) continue;
        win.minimized = true;
        if (!win.minimized) continue;
        pending.focus = client;
        if (pending.windows.has(win)) continue;

        const forget = () => {
            win.minimizedChanged.disconnect(onMinimizedChanged);
            win.closed.disconnect(forget);
            pending.windows.delete(win);
            if (!pending.windows.size && minimizedOtherWindows.get(key) === pending)
                minimizedOtherWindows.delete(key);
        };
        const onMinimizedChanged = () => { if (!win.minimized) forget(); };
        win.minimizedChanged.connect(onMinimizedChanged);
        win.closed.connect(forget);
        pending.windows.set(win, forget);
        minimizedOtherWindows.set(key, pending);
    }
});

function getAdjacentDesktop(offset) {
    const desktops = workspace.desktops;
    if (desktops.length < 2)
        return null;
    const index = desktops.indexOf(workspace.currentDesktop);
    if (index < 0)
        return null;
    return desktops[(index + offset + desktops.length) % desktops.length];
}

function switchDesktop(offset) {
    const target = getAdjacentDesktop(offset);
    if (target)
        workspace.currentDesktop = target;
}

function moveActiveWindowToDesktop(offset) {
    const client = workspace.activeWindow;
    const target = getAdjacentDesktop(offset);
    if (!client || !client.normalWindow || !target)
        return;
    client.desktops = [target];
    workspace.currentDesktop = target;
}

registerShortcut("TileWindow: Desktop Left", "TileWindow: Desktop Left", "Ctrl+Meta+Left", function() {
    switchDesktop(-1);
});

registerShortcut("TileWindow: Desktop Right", "TileWindow: Desktop Right", "Ctrl+Meta+Right", function() {
    switchDesktop(1);
});

registerShortcut("TileWindow: Move Window and Follow to Next Desktop", "TileWindow: Move Window and Follow to Next Desktop", "Ctrl+Meta+N", function() {
    moveActiveWindowToDesktop(1);
});

registerShortcut("TileWindow: Move Window and Follow to Previous Desktop", "TileWindow: Move Window and Follow to Previous Desktop", "Ctrl+Meta+P", function() {
    moveActiveWindowToDesktop(-1);
});
