import assert from 'node:assert/strict';
import {test} from 'node:test';
import {popupLeft, ringFrame, ringSteps} from '../panel-stats@lu5je0/linux.ts';

const ring = (sweep, green) => [{radius: 6.85, sweep, color: [60, green, 134]}];

test('弧长与颜色同步缓出，动画被打断时从当前帧开始', () => {
    const start = ring(1, 80), end = ring(3, 120);
    assert.deepEqual(ringFrame(start, end, 0), start);
    const mid = ringFrame(start, end, 0.5);
    assert.deepEqual(mid, ring(2.5, 110));
    assert.deepEqual(ringFrame(mid, start, 0), mid);
    assert.deepEqual(ringFrame(mid, start, 1.1), start);
});

test('双环小幅变色减少重绘，圆头淡入和大幅变化保留完整动画', () => {
    const base = ring(1, 80);
    assert.equal(ringSteps(base, ring(1.06, 80), 1), 2);
    assert.equal(ringSteps(base, ring(1.06, 80), 2), 4);
    assert.equal(ringSteps(base, ring(1, 120), 1), 8);
    assert.equal(ringSteps(base, ring(0, 80), 1), 8);
});

test('打开时左右各留 8 像素，支持负坐标副屏和窄工作区', () => {
    assert.equal(popupLeft(35, 0, 1280, 376), 8);
    assert.equal(popupLeft(1272, 0, 1280, 376), 896);
    assert.equal(popupLeft(-960, -1920, 1920, 376), -1148);
    assert.equal(popupLeft(-22, -1920, 1920, 376), -384);
    assert.equal(popupLeft(0, 0, 384, 376), 4);
});
