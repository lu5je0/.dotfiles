// The reference fades out over 76 points for a 30-point panel.
export const fadeHeight = height => Math.round(height * 76 / 30);

export function opacity(t) {
    return 0.31 * (1 - t ** 3 * (10 - 15 * t + 6 * t ** 2));
}

export function luma(r, g, b) {
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

// Prefer dark glyphs only if most of the strip is light. A bright cloud on
// one side of a dark landscape still needs a shade behind white glyphs.
export function contrast(samples) {
    const bright = samples.filter(value => value >= 155).length;
    const darkInk = bright >= samples.length * 0.8;
    return {darkInk, shade: bright > 0 && !darkInk};
}

export function sampleStrip(image, monitor, panelHeight, zoom) {
    const {width, height, rowstride, n_channels: channels} = image;
    const scale = Math.max(monitor.width / width, monitor.height / height);
    const left = zoom ? (width - monitor.width / scale) / 2 : 0;
    const top = zoom ? (height - monitor.height / scale) / 2 : 0;
    const band = panelHeight / (zoom ? scale : monitor.height / height);
    const pixels = image.get_pixels();
    const samples = [];
    for (let i = 0; i < 96; i++) {
        const x = Math.floor(left + (width - 2 * left) * (i + 0.5) / 96);
        for (const f of [0.2, 0.5, 0.8]) {
            const y = Math.min(height - 1, Math.floor(top + band * f));
            const p = y * rowstride + x * channels;
            samples.push(luma(pixels[p], pixels[p + 1], pixels[p + 2]));
        }
    }
    return contrast(samples);
}
