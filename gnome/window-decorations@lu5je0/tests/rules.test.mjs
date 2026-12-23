import assert from 'node:assert/strict';
import {test} from 'node:test';
import {decoration, parseRules, selectRule} from '../rules.js';

test('desktop IDs are case insensitive; unlisted applications bypass the effect', () => {
    const rules = parseRules(JSON.stringify({rules: [{match: ['Codex.desktop'], radius: 6}]}));
    assert.equal(selectRule(rules, ['codex'])?.radius, 6);
    assert.equal(selectRule(rules, ['kitty']), null);
});

test('per-app values inherit defaults independently; first disabled match blocks later rules', () => {
    const rules = parseRules(JSON.stringify({defaults: {radius: 10, shadow: false}, rules: [
        {match: ['codex'], enabled: false},
        {match: ['codex'], radius: 4},
        {match: ['kitty'], corners: false, shadow: true, shadowStrength: 70},
    ]}));
    assert.equal(selectRule(rules, ['codex']).enabled, false);
    const kitty = selectRule(rules, ['kitty']);
    assert.equal(kitty.radius, 10);
    assert.equal(decoration(selectRule(rules, ['codex']), false, false), null);
    assert.deepEqual(decoration(kitty, false, false), {radius: 0, smoothing: 0.25, strength: 0.7});
    assert.equal(decoration(kitty, false, true), null);
});

test('corners and shadow may be configured separately, with zero shadow allocating no shadow', () => {
    const [rule] = parseRules(JSON.stringify({rules: [{match: ['editor'], corners: true, radius: 5, shadowStrength: 0}]}));
    assert.deepEqual(decoration(rule, false, false), {radius: 5, smoothing: 0.25, strength: 0});
    assert.equal(decoration({...rule, corners: false}, false, false), null);
});

test('reject invalid rules instead of silently broadening the affected applications', () => {
    for (const entry of [
        {match: []}, {match: [' ']}, {match: [42]}, {match: ['codex'], radius: -1},
        {match: ['codex'], radius: 1.5}, {match: ['codex'], smoothing: 2},
        {match: ['codex'], shadow: 'yes'}, {match: ['codex'], shadowStrength: 201},
        {match: ['codex'], raduis: 8},
    ]) assert.throws(() => parseRules(JSON.stringify({rules: [entry]})));
    assert.throws(() => parseRules('{'));
    assert.throws(() => parseRules(JSON.stringify({default: {}, rules: []})));
    assert.equal(parseRules(JSON.stringify({rules: []})).length, 0);
});

test('maximized apps retain rounded corners without shadow and fullscreen is independent', () => {
    const rules = parseRules(JSON.stringify({rules: [
        {match: ['terminal'], maximized: false}, {match: ['*'], radius: 16},
    ]}));
    const files = selectRule(rules, ['org.gnome.Nautilus']);
    assert.deepEqual(decoration(files, true, false), {radius: 16, smoothing: 0.25, strength: 0});
    assert.equal(decoration(files, true, true), null);
    assert.equal(decoration({...files, fullscreen: true}, true, true).radius, 16);
    assert.equal(decoration(selectRule(rules, ['terminal']), true, false), null);
    assert.equal(decoration(null, true, false), null);
});
