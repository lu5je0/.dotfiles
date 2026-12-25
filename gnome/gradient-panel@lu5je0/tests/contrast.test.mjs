import assert from 'node:assert/strict';
import test from 'node:test';
import {contrast, fadeHeight, opacity, sampleStrip} from '../contrast.js';

test('light and dark solids retain the original wallpaper', () => {
    assert.deepEqual(contrast([255]), {darkInk: true, shade: false});
    assert.deepEqual(contrast([0]), {darkInk: false, shade: false});
    assert.deepEqual(contrast([255, 130, 20]), {darkInk: false, shade: true});
});

test('black overlay follows the measured soft fade and ends without a step', () => {
    assert.equal(fadeHeight(30), 76);
    assert.equal(fadeHeight(32), 81);
    for (const [y, white] of [[0, 176], [12, 178], [24, 189], [40, 216], [64, 251], [76, 255]])
        assert.ok(Math.abs(255 * (1 - opacity(y / 76)) - white) <= 4);
    for (let i = 1; i <= 152; i++)
        assert.ok(opacity(i / 152) <= opacity((i - 1) / 152));
    assert.equal(opacity(1), 0);
});

const monitor = {width: 1600, height: 900};
function picture(width, height, channels, light) {
    const rowstride = width * channels + 4;
    const pixels = new Uint8Array(rowstride * height);
    for (let y = 0; y < height; y++) {
        for (let x = 0; x < width; x++) {
            const p = rowstride * y + x * channels;
            pixels.fill(light(x, y) ? 255 : 0, p, p + 3);
        }
    }
    return {width, height, rowstride, n_channels: channels, get_pixels: () => pixels};
}

test('zoom samples only the visible top strip of a tall image', () => {
    const image = picture(160, 160, 4, (_x, y) => y >= 35 && y <= 38);
    assert.equal(sampleStrip(image, monitor, 32, true).darkInk, true);
    assert.equal(sampleStrip(image, monitor, 32, false).darkInk, false);
});

test('zoom ignores the clipped sides of a panorama and respects padded RGB rows', () => {
    const image = picture(320, 90, 3, x => x < 80 || x >= 240);
    assert.equal(sampleStrip(image, monitor, 32, true).shade, false);
    assert.equal(sampleStrip(image, monitor, 32, false).shade, true);
});
