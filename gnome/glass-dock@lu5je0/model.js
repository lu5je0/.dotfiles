// At 40 pt the Mac launch trace reaches 13 pt, returning every 700 ms.
// Finish the current arc even if the first window maps halfway through.
export const PERIOD = 700;

export function overlaps(a, b) {
    return a.x < b.x + b.width && b.x < a.x + a.width &&
        a.y < b.y + b.height && b.y < a.y + a.height;
}

// Preserve favorites temporarily unavailable on this machine. Only write
// the final order, so other observers never see an intermediate unpin.
export function favoriteDrop(ids, favorites, id, index) {
    const before = favorites[index];
    if (before === id)
        return ids;
    const next = ids.filter(key => key !== id);
    const pos = next.indexOf(before);
    next.splice(pos < 0 ? next.length : pos, 0, id);
    return next;
}

export function rise(phase, size) {
    const t = Math.max(0, Math.min(1, phase));
    return size * 0.325 * 4 * t * (1 - t);
}

export function itemsFor(favorites, running, folders) {
    const result = [];
    const seen = new Set();
    for (const group of [favorites, running]) {
        const head = result.length;
        for (const app of group) {
            const id = app.get_id();
            if (seen.has(id))
                continue;
            seen.add(id);
            result.push({id, app, separator: !!head && result.length === head});
        }
    }
    if (folders)
        result.push({id: '#downloads', separator: result.length > 0}, {id: '#trash'});
    result.push({id: '#applications', separator: !folders && result.length > 0});
    return result;
}

// Return positions relative to the glass.
export function geometry(monitor, panel, items, requested, position) {
    const vertical = position !== 'bottom';
    const available = vertical ? monitor.height - panel : monitor.width;
    const gaps = items.filter(item => item.separator).length;
    // 40 pt tiles on the reference have a 42 pt pitch, 61 pt across
    // separators, and 24 pt from the first/last centre to the rounded end.
    const length = Math.max(1, items.length * 1.05 + gaps * 0.475 + 0.15);
    const size = Math.min(requested, Math.max(1, Math.floor((available - 16) / length)));
    const extent = Math.round(size * length);
    const depth = Math.round(size * 1.35);
    const margin = Math.min(5, Math.round(size * 0.125));
    // On macOS a maximized window stops one point before the glass.
    // Base this on the rendered depth, including when the icon row shrinks.
    const reserve = depth + margin + 1;
    const width = vertical ? depth : extent;
    const height = vertical ? extent : depth;
    const start = Math.round((available - extent) / 2);
    const x = monitor.x + (vertical ? (position === 'right' ? monitor.width - width - margin : margin) : start);
    const y = monitor.y + (vertical ? panel + start : monitor.height - height - margin);
    const sign = position === 'left' ? 1 : -1;
    const pitch = size * 1.05;
    const origin = vertical ? y - monitor.y : x - monitor.x;
    const dividers = [];
    let cursor = size * 0.075;
    const slots = items.map(item => {
        if (item.separator) {
            const position = Math.floor(cursor + size * 0.2375);
            const {offset, thickness} = dividerMetrics(origin, position, monitor.geometry_scale ?? 1);
            dividers.push({center: position + offset + thickness / 2, thickness});
            cursor += size * 0.475;
        }
        const center = Math.round(cursor + pitch / 2);
        cursor += pitch;
        return {center};
    });
    return {x, y, width, height, margin, size, depth, extent, pitch, reserve, slots, dividers, sign, vertical};
}

// Snap both edges to device pixels relative to the monitor, including the
// centred Dock's offset. Separate one-point bars can otherwise rasterize
// to different widths under fractional scaling.
export function dividerMetrics(origin, position, scale) {
    const pixels = Math.max(1, Math.round(scale));
    const start = (origin + position) * scale;
    const snapped = Math.round(start + (scale - pixels) / 2);
    return {offset: (snapped - start) / scale, thickness: pixels / scale};
}

// Keep the launch size and hit target independent of the icon theme's
// transparent margins. At 40 pt the artwork spans 32 pt and the dot 4 pt.
export function tileMetrics({size, depth, sign}, coverage = 1) {
    const target = Math.round(size * 0.8);
    const icon = Math.min(size, Math.round(target / Math.max(coverage, 0.8)));
    const dot = size < 33 ? 3 : 4;
    const center = depth / 2;
    const outer = sign < 0 ? depth - 6 : 6;
    return {icon, dot, cross: Math.round(center - icon / 2), outer: Math.floor(outer - dot / 2)};
}

export function badgeMetrics(size, count) {
    const text = count > 99 ? '99+' : String(count);
    const height = Math.round(size * 0.4);
    const width = height + Math.round((text.length - 1) * size * 0.125);
    const offset = size * 0.3125;
    return {text, width, height, offset, font: Math.round(size * 0.275)};
}

export function iconCoverage(pixels, width, height, stride, channels) {
    if (channels !== 4)
        return 1;
    let left = width, top = height, right = -1, bottom = -1;
    for (let y = 0; y < height; y++) {
        for (let x = 0; x < width; x++) {
            if (pixels[y * stride + x * channels + 3] < 128)
                continue;
            left = Math.min(x, left);
            right = Math.max(x, right);
            top = Math.min(y, top);
            bottom = Math.max(y, bottom);
        }
    }
    if (right < 0)
        return 1;
    return Math.max(right - left + 1, bottom - top + 1) / Math.max(width, height);
}

// Magnification keeps each expanded pair tangent. Clamp the entire row
// together, so hovering at either end never clips an icon off-screen.
export function wave(slots, pitch, focus, strength, space) {
    const weight = slots.map(({center}) => Math.exp(-0.5 * ((center - focus) / (pitch * 1.21)) ** 2));
    const total = weight.reduce((a, b) => a + b, 0) * pitch;
    const amplitude = Math.min(0.62 * strength, total > 0 ? 2 * space / total : 0);
    let shift = -total * amplitude / 2;
    return weight.map(w => {
        const growth = amplitude * w;
        const offset = shift + growth * pitch / 2;
        shift += growth * pitch;
        return {offset, scale: 1 + growth};
    });
}
