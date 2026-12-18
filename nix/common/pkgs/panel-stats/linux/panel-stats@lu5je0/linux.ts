export type Ring = {radius: number; sweep: number; color: number[]};

export function ringFrame(from: Ring[], to: Ring[], progress: number) {
    if (progress >= 1)
        return to;

    const eased = 1 - (1 - progress) ** 2;
    const mix = (a: number, b: number) => a + (b - a) * eased;
    return to.map(({radius, sweep, color}, i) => ({
        radius,
        sweep: mix(from[i].sweep, sweep),
        color: color.map((channel, j) => mix(from[i].color[j], channel)),
    }));
}

// 弧长和颜色小幅变化时减少重绘，圆头淡入淡出仍使用完整帧数。
export function ringSteps(from: Ring[], to: Ring[], scale: number) {
    let steps = 2;
    for (const [i, ring] of to.entries()) {
        const previous = from[i];
        if ((ring.sweep === 0) !== (previous.sweep === 0))
            return 8;
        const distance = Math.abs(ring.sweep - previous.sweep) * ring.radius * scale;
        const colorDelta = Math.max(...ring.color.map((c, j) => Math.abs(c - previous.color[j])));
        steps = Math.max(steps, Math.ceil(distance / 0.25), Math.ceil(colorDelta / 4));
    }
    return Math.min(8, steps);
}

export function popupLeft(center: number, origin: number, width: number, panel: number) {
    const available = Math.max(0, width - panel);
    const margin = Math.min(8, available / 2);
    return Math.round(Math.max(origin + margin, Math.min(center - panel / 2, origin + available - margin)));
}
