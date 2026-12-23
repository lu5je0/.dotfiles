// Each display and workspace has its own ordered list. The first member is
// the last focused window. Identity survives a change in stacking order.
export class Stages {
    groups = [];
    active = null;

    groupOf(window) {
        return this.groups.find(group => group.includes(window));
    }

    sync(windows, focus, appId, groupApps) {
        this.appId = groupApps ? appId : null;
        const live = new Set(windows);
        for (const group of this.groups) {
            for (let i = group.length - 1; i >= 0; i--) {
                if (!live.has(group[i]))
                    group.splice(i, 1);
            }
        }
        this.groups = this.groups.filter(group => group.length);
        const known = new Set(this.groups.flat());
        for (const window of windows) {
            if (known.has(window))
                continue;
            const app = groupApps && appId(window);
            const group = app && this.groups.find(g => g.some(w => appId(w) === app));
            if (group)
                group.push(window);
            else
                this.groups.push([window]);
        }
        if (live.has(focus))
            this.select(this.groupOf(focus), focus);
        else if (!this.groups.includes(this.active))
            this.select(this.groups.find(g => g.some(w => !w.minimized)) ?? null);
    }

    select(group, focus = group?.[0]) {
        if (!group) {
            this.active = null;
            return;
        }
        // Swap with the selected slot so unrelated cards stay under the pointer.
        const slot = this.groups.indexOf(group);
        if (this.groups.includes(this.active)) {
            this.groups[slot] = this.active;
            this.groups[0] = group;
        } else {
            this.groups.splice(slot, 1);
            this.groups.unshift(group);
        }
        this.active = group;
        group.splice(group.indexOf(focus), 1);
        group.unshift(focus);
    }

    join(window) {
        const group = this.groupOf(window);
        if (!group || group === this.active)
            return;
        // Only pull the chosen window off the stack. Keep its siblings in place.
        group.splice(group.indexOf(window), 1);
        if (!group.length)
            this.groups.splice(this.groups.indexOf(group), 1);
        if (!this.active) {
            this.active = [];
            this.groups.unshift(this.active);
        }
        this.active.unshift(window);
    }

    returnStack(window) {
        const app = this.appId?.(window);
        return app && this.recent.find(group => group.every(w => this.appId(w) === app));
    }

    canSeparate(window) {
        return this.active?.length > 1 && this.active.includes(window);
    }

    separate(window) {
        if (!this.canSeparate(window))
            return;
        this.active.splice(this.active.indexOf(window), 1);
        const stack = this.returnStack(window);
        if (stack)
            stack.unshift(window);
        else
            this.groups.splice(1, 0, [window]);
    }

    get recent() {
        return this.groups.filter(g => g !== this.active);
    }
}

export function strip(area, count, flat = false) {
    // Allow about 160 logical pixels per slot, with room to scroll on small screens.
    const slots = Math.min(count, 6, Math.max(3, Math.floor((area.height - 12) / 160)));
    const height = Math.min(190, (area.height - 12) / Math.max(slots, 5.45));
    return {
        x: area.x, y: Math.round(area.y + (area.height - slots * height) / 2),
        width: flat
            ? Math.round(Math.min(area.width * 0.18, height * 1.8))
            : Math.min(210, Math.round(area.width * 0.112), Math.round(height * 1.24)),
        height, slots, flat,
    };
}

// Anchor the preview at the midpoint of its left edge, keeping the badge
// and the pointer target stationary while the image grows.
export function hoverFrame(frame) {
    return {...frame, width: frame.width * 1.04, height: frame.height * 1.04,
        y: frame.y - frame.height * 0.02};
}

export function thumbnail(layout, index, depth, rect) {
    const compression = layout.flat ? 1 : 0.84;
    const scale = Math.min((layout.width - 18) / (rect.width * compression),
        layout.height * 0.84 / rect.height);
    const width = rect.width * scale * compression;
    const height = rect.height * scale;
    const offset = Math.min(depth, 2);
    return {
        x: layout.x + 16 - offset * 5,
        y: layout.y + layout.height * (index + 0.5) - height / 2 - offset * 7,
        width, height, tilt: layout.flat ? 0 : 0.145,
        horizon: layout.y + layout.height * layout.slots / 2,
    };
}

// The left edge stays vertical and full height. Both horizontal edges
// converge towards a shared vanishing point on the display midline.
export function projection({x, y, width, height, tilt, horizon}, sourceWidth, sourceHeight) {
    return [
        (width * (1 + tilt) + x * tilt) / sourceWidth, horizon * tilt / sourceWidth, 0, tilt / sourceWidth,
        0, height / sourceHeight, 0, 0,
        0, 0, 1, 0,
        x, y, 0, 1,
    ];
}

export function interpolate(from, to, progress) {
    const result = {};
    for (const key of ['x', 'y', 'width', 'height', 'tilt', 'horizon'])
        result[key] = from[key] + (to[key] - from[key]) * progress;
    return result;
}

// The initial pointer press may precede grab-op-begin by the GTK drag threshold.
// Recover it from Mutter's first movement, including the client shadow margins.
export function dragAnchor(initial, moved, x, y) {
    const u = (x - moved.x) / moved.width;
    const v = (y - moved.y) / moved.height;
    return {u, v, startX: initial.x + u * initial.width};
}

export function dragFrame(full, card, x, y, {u, v, startX}, layout) {
    // Keep the trigger near the strip even for very wide windows.
    const begin = Math.min(startX, layout.x + layout.width * 1.5);
    const end = Math.min(begin - 1, layout.x + layout.width * 0.35);
    const t = Math.max(0, Math.min(1, (begin - x) / (begin - end)));
    if (t === 0)
        return null;
    const p = t * t * (3 - 2 * t);
    const frame = interpolate(full, card, p);
    // Invert the perspective transform at the grabbed point. The card only
    // travels to its slot after release, even when partly outside the monitor.
    const depth = u * frame.tilt;
    frame.x = x - u * frame.width * (1 + frame.tilt) / (1 + depth);
    frame.y = y - v * frame.height + (y - frame.horizon) * depth;
    return frame;
}

// The right edge follows the easing curve. The left edge swings inward as
// the window turns, then straightens. Phase runs from card (0) to window (1).
export function flightFrame(base, full, phase) {
    const bend = 4 * phase * (1 - phase) * (1.4 - 0.8 * phase);
    const inset = Math.min(base.width * 0.4, full.width * 0.095 * bend);
    const extra = full.height * 0.055 * bend;
    return {...base, x: base.x + inset, width: base.width - inset,
        y: base.y - extra / 2, height: base.height + extra,
        tilt: base.tilt + (0.43 - base.tilt) * bend};
}
