import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {test} from 'node:test';
import {decoration, parseRules, selectRule} from '../rules.js';

test('all configured apps and maximized unlisted windows use the same 12px radius', () => {
    const rules = parseRules(readFileSync(new URL('../config.json', import.meta.url), 'utf8'));
    for (const id of ['chatgpt.desktop', 'Codex', 'antigravity', 'PeaZip', '2048']) {
        const rule = selectRule(rules, [id]);
        assert.equal(decoration(rule, false, false).radius, 12);
        assert.equal(decoration(rule, true, false).radius, 12);
    }
    for (const ids of [['unlisted.desktop'], []]) {
        const rule = selectRule(rules, ids);
        assert.equal(rule, null);
        assert.equal(decoration(rule, false, false, rules.defaults), null);
        assert.deepEqual(decoration(rule, true, false, rules.defaults),
            {radius: 12, smoothing: 0.25, strength: 1});
        assert.equal(decoration(rule, true, true, rules.defaults), null);
    }
});

test('maximizing without an enabled rule uses the current defaults, even with an empty list', () => {
    for (const rules of [[], [{match: ['editor'], enabled: false}]]) {
        const config = parseRules(JSON.stringify({defaults: {radius: 17, smoothing: 0.5}, rules}));
        const rule = selectRule(config, ['editor']);
        assert.deepEqual(decoration(rule, true, false, config.defaults),
            {radius: 17, smoothing: 0.5, strength: 1});
        assert.equal(decoration(rule, false, false, config.defaults), null);
    }
});

test('desktop IDs are case insensitive; unlisted applications have no matching rule', () => {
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
    const {rules: [rule]} = parseRules(JSON.stringify({rules: [{match: ['editor'], corners: true, radius: 5, shadowStrength: 0}]}));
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
    assert.equal(parseRules(JSON.stringify({rules: []})).rules.length, 0);
});

test('maximized apps retain rounded corners and shadow and fullscreen is independent', () => {
    const rules = parseRules(JSON.stringify({rules: [
        {match: ['terminal'], maximized: false}, {match: ['*'], radius: 16},
    ]}));
    const files = selectRule(rules, ['org.gnome.Nautilus']);
    assert.deepEqual(decoration(files, true, false), {radius: 16, smoothing: 0.25, strength: 1});
    assert.equal(decoration({...files, shadow: false}, true, false).strength, 0);
    assert.equal(decoration({...files, shadowStrength: 70}, true, false).strength, 0.7);
    assert.equal(decoration({...files, fullscreen: true}, true, true).strength, 0);
    assert.equal(decoration(files, true, true), null);
    assert.equal(decoration({...files, fullscreen: true}, true, true).radius, 16);
    assert.equal(decoration(selectRule(rules, ['terminal']), true, false), null);
    assert.deepEqual(decoration(null, true, false), {radius: 12, smoothing: 0.25, strength: 1});
});
