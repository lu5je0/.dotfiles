// Keep inactive apps in the order so restarting an app does not move it.
export function move(layout, id, hidden, before = null) {
    if (before === id)
        return layout;
    const result = layout.filter(([key]) => key !== id);
    const index = result.findIndex(([key]) => key === before);
    result.splice(index < 0 ? result.length : index, 0, [id, hidden]);
    return result;
}

export function gridColumns(count) {
    return Math.min(4, Math.ceil(Math.sqrt(count)));
}

export function gridDestination(cells, id, x, y, top = -Infinity, bottom = Infinity) {
    const visible = cells.filter(c => c.bottom > top && c.top < bottom);
    if (!visible.length)
        return null;
    // Pick the row first, including the blank space after a short last row.
    const dy = c => Math.abs(y - (c.top + c.bottom) / 2);
    const dx = c => Math.abs(x - c.center);
    const cell = visible.reduce((best, next) => {
        if (dy(next) === dy(best))
            return dx(next) < dx(best) ? next : best;
        return dy(next) < dy(best) ? next : best;
    });
    const index = cells.indexOf(cell);
    // Dropping near the center takes the target's slot, from either direction.
    const nearCenter = dx(cell) <= (cell.right - cell.left) / 4;
    const after = nearCenter ? index > cells.findIndex(c => c.id === id) : x > cell.center;
    return {
        hidden: true,
        before: cell.id === id ? id : cells[index + Number(after)]?.id,
        marker: {
            x: after ? cell.right : cell.left,
            top: Math.max(top, cell.top),
            height: Math.min(bottom, cell.bottom) - Math.max(top, cell.top),
        },
    };
}

export function destination(x, arrow, pinned, id, hidden, belowPanel = false) {
    if (!hidden && (belowPanel || (arrow && x >= arrow.left && x < arrow.right)))
        return {hidden: true};
    const next = pinned.find(item => item.id !== id && x < item.center);
    return {hidden: false, before: next?.id};
}

export function endpoint(service, sender) {
    const slash = service.indexOf('/');
    const bus = slash < 0 ? service : service.slice(0, slash);
    const path = slash < 0 ? '/StatusNotifierItem' : service.slice(slash);
    return {bus: bus || sender, path};
}

// Wine's menu builder lowercases StartupWMClass, but the tray keeps the executable's case.
export function wineTrayItem(app, items) {
    if (!app.get_id()?.startsWith('wine-') || app.get_n_windows() !== 0)
        return null;
    const exe = app.get_app_info()?.get_startup_wm_class()?.toLowerCase();
    if (!exe?.endsWith('.exe'))
        return null;
    let match = null;
    for (const item of items) {
        const {XWine, Id, Status, ItemIsMenu} = item.props;
        if (!XWine || Status === 'Passive' || ItemIsMenu || Id?.toLowerCase() !== exe)
            continue;
        // Different prefixes or multiple icons can share the same executable name.
        if (match)
            return null;
        match = item;
    }
    return match;
}

// XWayland may report a stale pointer while the pointer is over the Shell panel.
export function wineMenuPosition(anchor, wmClass, frame) {
    if (anchor.app !== wmClass?.toLowerCase())
        return null;
    const {area, x, y} = anchor;
    if (frame.width <= 0 || frame.height <= 0 || frame.width > area.width || frame.height > area.height)
        return null;
    return {
        x: Math.max(area.x, Math.min(Math.round(x - frame.width / 2), area.x + area.width - frame.width)),
        y: Math.max(area.y, Math.min(y, area.y + area.height - frame.height)),
    };
}

// Fractional scaling can leave the theme at 1× while Clutter requests 2× textures.
export function textureSize(iconSize, themeScale, resourceScale) {
    return Math.ceil(iconSize * themeScale * resourceScale);
}

// SNI pixmaps contain ARGB in network byte order. Prefer downscaling to upscaling.
export function pixmap(images, size) {
    const valid = images.filter(([w, h, bytes]) =>
        w > 0 && h > 0 && w <= 1024 && h <= 1024 && bytes.length === w * h * 4);
    const weight = ([, h]) => h >= size ? h : 2048 - h;
    const best = valid.sort((a, b) => weight(a) - weight(b))[0];
    if (!best)
        return null;

    const [width, height, argb] = best;
    const rgba = new Uint8Array(argb.length);
    for (let i = 0; i < argb.length; i += 4) {
        rgba[i] = argb[i + 1];
        rgba[i + 1] = argb[i + 2];
        rgba[i + 2] = argb[i + 3];
        rgba[i + 3] = argb[i];
    }
    return {width, height, rgba};
}

export function menuLabel(text) {
    return text.replace(/__|_/g, match => match === '__' ? '_' : '');
}
