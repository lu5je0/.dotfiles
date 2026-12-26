import assert from 'node:assert/strict';
import test from 'node:test';
import {alpha, fadeHeight} from '../contrast.js';

test('2× gradient matches the measured white-background profile and fades without a step', () => {
    assert.equal(fadeHeight, 76);
    assert.equal(alpha.length, 152);
    for (const [row, white] of [[0, 176], [24, 178], [48, 189], [80, 216], [128, 251], [151, 255]])
        assert.equal(255 - alpha[row], white);
    for (let i = 1; i < alpha.length; i++)
        assert.ok(alpha[i - 1] - alpha[i] === 0 || alpha[i - 1] - alpha[i] === 1);
});
