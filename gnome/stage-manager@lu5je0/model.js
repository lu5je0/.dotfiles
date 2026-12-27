// Mutter sorts minimized windows last. Only user-minimized windows belong
// in that tier: the compositor also minimizes the windows behind our cards.
export class SwitchHistory {
    _order = new WeakMap();
    _sequence = 0;

    focus(window) {
        if (window)
            this._order.set(window, ++this._sequence);
    }

    compare(a, b, parked, deferPinned = null) {
        const rank = w => w.minimized && !parked.has(w) ? 2 : deferPinned?.(w) ? 1 : 0;
        const priority = rank(a) - rank(b);
        if (priority)
            return priority;
        const recent = (this._order.get(b) ?? 0) - (this._order.get(a) ?? 0);
        // Windows already open at enable time have no focus history yet.
        return recent || b.get_user_time() - a.get_user_time();
    }

    previousStage(groups, parked) {
        // Slot order is visual. Rank each stage by its front window without
        // moving the other cards or changing the order within a stack.
        let previous = null;
        for (const group of groups) {
            if (!previous || this.compare(group[0], previous[0], parked) < 0)
                previous = group;
        }
        return previous;
    }
}

// Each display and workspace has its own ordered list. The first member is
// the last focused window. Identity survives a change in stacking order.
export class Stages {
    groups = [];
    active = null;

    groupOf(window) {
        return this.groups.find(group => group.includes(window));
    }

    sync(windows, focus, appId, groupApps, joinWindow = null) {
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
            // An explicit join takes precedence over an existing app stack.
            if (window === joinWindow && this.active?.length) {
                this.active.push(window);
                continue;
            }
            const app = groupApps && appId(window);
            // Keep pre-minimized windows off the stage on startup, regardless
            // of tab-list order. A newly opened window can rejoin a known stack.
            const group = app && this.groups.find(g => g.some(w => appId(w) === app) &&
                (g[0].minimized === window.minimized || (!window.minimized && known.has(g[0]))));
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

    // Unpinning leaves the visible desktop intact, even if another card
    // belongs to the same app. sync() will put the focused member first.
    unpin(window) {
        if (window.minimized || this.groupOf(window))
            return;
        if (!this.active) {
            this.active = [];
            this.groups.unshift(this.active);
        }
        this.active.push(window);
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

    parkMinimized(windows) {
        const parked = this.active?.filter(w => windows.includes(w));
        if (!parked?.length)
            return;
        if (parked.length === this.active.length)
            this.select(null);
        else
            parked.forEach(w => this.separate(w));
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
    // The clickable slot includes the left inset and two pixels on the right.
    const cardWidth = flat
        ? Math.round(Math.min(area.width * 0.18, height * 1.8)) - 18
        : Math.min(210, Math.round(area.width * 0.112), Math.round(height * 1.24));
    return {
        x: area.x, y: Math.round(area.y + (area.height - slots * height) / 2),
        width: cardWidth + 18, cardWidth,
        height, slots, flat,
    };
}

// Measure the visible card in logical pixels, excluding client shadow margins.
export function cardRadius(width, height) {
    const short = Math.min(width, height);
    return Math.min(short / 2, 11, Math.max(7, short * 0.07));
}

// Fit the card edges and the unshaded fraction separately. A cascade of
// equal first-order filters gives a smooth start and a monotonic tail.
export const CARD_MS = 440;

function response(order, rate, taper = 0) {
    const sample = t => {
        // The last tenth of the brightness change takes longer than the zoom.
        const x = t * rate / (1 + taper * t);
        let term = 1;
        let sum = 1;
        for (let i = 1; i < order; i++) {
            term *= x / i;
            sum += term;
        }
        return 1 - Math.exp(-x) * sum;
    };
    const end = sample(CARD_MS / 1000);
    return ms => sample(Math.min(CARD_MS, Math.max(0, ms)) / 1000) / end;
}

export const cardMotion = {
    grow: response(5, 28.9),
    shrink: response(5, 30.5),
    brighten: response(4, 28.5, 0.86),
    dim: response(3, 19.6),
    press: response(4, 23.1),
};

function scaleCard(frame, scale) {
    return {...frame, width: frame.width * scale, height: frame.height * scale,
        x: frame.x + frame.width * (1 - scale) / 2,
        y: frame.y + frame.height * (1 - scale) / 2};
}

export function hoverFrame(frame) {
    return scaleCard(frame, 1.08);
}

export function pressedFrame(frame) {
    return scaleCard(frame, 0.92);
}

export function thumbnail(layout, index, depth, rect) {
    // The temporary strip shows a flat aspect-fit preview. Permanent cards
    // use a minimum projected height for small windows and size-dependent
    // perspective. Fit the width cap before projecting, so both edges of
    // ultrawide windows scale together.
    const maxWidth = layout.cardWidth;
    let width, height, tilt;
    if (layout.flat) {
        const scale = Math.min(maxWidth / rect.width, layout.height * 0.84 / rect.height);
        width = rect.width * scale;
        height = rect.height * scale;
        tilt = 0;
    } else {
        const ratio = rect.width / rect.height;
        const depthScale = 0.103 / maxWidth;
        const natural = Math.max(layout.height * 0.59, rect.height * 0.18);
        const limit = maxWidth / (0.73 - depthScale * maxWidth);
        height = Math.min(natural, layout.height * 0.89, limit / ratio);
        const front = height * ratio;
        width = 0.73 * front / (1 + depthScale * front);
        tilt = width / (maxWidth * 6.8 - width);
    }
    const offset = Math.min(depth, 2);
    return {
        x: layout.x + 16 - offset * 5,
        y: layout.y + layout.height * (index + 0.5) - height / 2 - offset * 7,
        width, height, tilt,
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

function smoothstep(t) {
    return t * t * (3 - 2 * t);
}

function anchoredFrame(frame, x, y, {u, v}) {
    // Invert the perspective transform so the grabbed pixel stays under
    // the pointer, even when the window extends beyond the monitor.
    const depth = u * frame.tilt;
    frame.x = x - u * frame.width * (1 + frame.tilt) / (1 + depth);
    frame.y = y - v * frame.height + (y - frame.horizon) * depth;
    return frame;
}

// Small pointer movements cancel a click before they lift a window.
// Measured thresholds on a 161 px wide strip are about 77 px horizontally
// and 55 px vertically, with a shorter travel on diagonals.
export function shouldLift(dx, dy, layout) {
    const x = Math.abs(dx) / Math.min(77, layout.cardWidth * 0.48);
    const y = Math.abs(dy) / Math.min(55, layout.height * 0.35);
    return x ** 1.5 + y ** 1.5 >= 1;
}

const liftResponse = x => 1 - (1 + x) * Math.exp(-x);
const liftEnd = liftResponse(5.7);
export const liftProgress = t => liftResponse(t * 5.7) / liftEnd;

// Reaching full size during a drag still allows a drop back on the strip.
export function pastStrip(x, layout, touch) {
    const margin = touch || layout.flat ? 0 : Math.min(46, layout.cardWidth * 0.285);
    return x > layout.x + layout.width + margin;
}

export function pullOffset(rect) {
    return {x: Math.min(48, rect.width / 4), y: Math.min(24, rect.height / 4)};
}

export function pullFrame(full, card, x, y, anchor, layout, lift = 1) {
    // On a 161 px strip, grabs at x=45, 78 and 112 all reached full
    // width after about 120 px of travel. Reverse along the same path.
    const travel = (layout.flat ? layout.width : layout.cardWidth) * 0.75;
    const t = Math.max(0, Math.min(1, (x - anchor.startX) / travel));
    const size = t + 0.085 * (1 - t) * smoothstep(Math.min(1, t * 5));
    const frame = interpolate(card, full, size * lift);
    frame.tilt = card.tilt * (1 - smoothstep(Math.min(1, t * lift / 0.6)));
    anchoredFrame(frame, x, y, anchor);
    // Move the grip from the pressed pixel to the upper-left title bar.
    const p = Math.min(1, t * 2);
    const blend = smoothstep(p);
    const left = card.x + x - anchor.startX;
    const top = card.y + y - anchor.startY;
    // Bridge the distance travelled while the pointer was still inside
    // the lift threshold, then keep the grip fixed for the rest of the drag.
    const follow = smoothstep(Math.min(1, lift * 2.5));
    frame.x = card.x + (left + (frame.x - left) * blend - card.x) * follow;
    frame.y = card.y + (top + (frame.y - top) * blend - card.y) * follow;
    return frame;
}

// The measured title-bar drag has nearly constant scale velocity between
// short acceleration and deceleration ramps. Integrate both ramps.
function dragProgress(t) {
    const start = 0.05;
    const end = 0.04;
    const distance = 1 - (start + end) / 2;
    if (t < start)
        return t * t / (2 * start * distance);
    if (t > 1 - end)
        return 1 - (1 - t) ** 2 / (2 * end * distance);
    return (t - start / 2) / distance;
}

export function dragFrame(full, card, x, y, anchor, layout) {
    // Keep the trigger near the strip even for very wide windows.
    const begin = Math.min(anchor.startX, layout.x + layout.cardWidth * 1.9);
    const end = layout.x + (begin - layout.x) * 0.516;
    if (begin <= end || x >= begin)
        return null;
    const t = Math.max(0, Math.min(1, (begin - x) / (begin - end)));
    const frame = interpolate(full, card, dragProgress(t));
    // Kitty stayed flat until its height fell from 694 to about 235 px.
    // Turn and foreshorten together, then invert the final projection.
    const turn = smoothstep(Math.max(0, Math.min(1, (t - 0.79) / 0.20)));
    frame.tilt = card.tilt * turn;
    const flatWidth = full.width * frame.height / full.height;
    frame.width = flatWidth + (frame.width - flatWidth) * turn;
    return anchoredFrame(frame, x, y, anchor);
}

// Fit the right edge, which is independent of the perspective bend. The
// expansion is critically damped. Parking accelerates a little more slowly.
export const FLIGHT_MS = 520;

function spring(entering, seconds, fromCard = false) {
    if (entering) {
        const t = (fromCard ? 2 * Math.PI / 0.38 : 17.57) * seconds;
        return 1 - (1 + t) * Math.exp(-t);
    }
    const angle = 4 * seconds;
    return 1 - Math.exp(-14.6 * seconds) * (Math.cos(angle) + 3.65 * Math.sin(angle));
}

// Normalize the truncated tail so the last frame hits the destination exactly.
const clickEnd = spring(true, FLIGHT_MS / 1000, true);
const enterEnd = spring(true, FLIGHT_MS / 1000);
const parkEnd = spring(false, FLIGHT_MS / 1000);

export function flightProgress(elapsedMs, entering, fromCard = false) {
    let ms = Math.max(0, Math.min(FLIGHT_MS, elapsedMs));
    if (fromCard) {
        // Relative to button-up, a click accelerates more gently than an
        // external activation. Remap the clock without delaying the first tick.
        const ramp = entering ? 35 : 28;
        ms *= (1 + ramp / FLIGHT_MS) * ms / (ms + ramp);
    }
    const seconds = ms / 1000;
    if (entering && fromCard)
        return spring(true, seconds, true) / clickEnd;
    return spring(entering, seconds) / (entering ? enterEnd : parkEnd);
}

// The right edge follows the easing curve. The left edge swings inward as
// the window turns, then straightens. Phase runs from card (0) to window (1).
export function flightFrame(base, full, phase) {
    // The near edge initially lags the linear height, then overtakes it.
    // Both deviations vanish at the endpoints, including on reversal.
    const envelope = 4 * phase * (1 - phase);
    const bend = envelope * (1.18 - 0.36 * phase);
    const inset = Math.min(base.width * 0.4, full.width * 0.101 * bend);
    const extra = full.height * (-0.034 + phase * (0.043 + 0.063 * phase)) * envelope;
    return {...base, x: base.x + inset, width: base.width - inset,
        y: base.y - extra / 2, height: base.height + extra,
        tilt: base.tilt + (0.282 - base.tilt) * bend * (0.74 + 0.46 * phase)};
}
