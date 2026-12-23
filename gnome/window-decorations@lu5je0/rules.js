const DEFAULTS = {
    enabled: true, corners: true, radius: 12, smoothing: 0.25,
    shadow: true, shadowStrength: 100, maximized: true, fullscreen: false,
};
const BOOLEANS = ['enabled', 'corners', 'shadow', 'maximized', 'fullscreen'];
const NUMBERS = {radius: [0, 50], smoothing: [0, 1], shadowStrength: [0, 200]};

function object(value, path) {
    if (!value || typeof value !== 'object' || Array.isArray(value))
        throw new Error(`${path} must be an object`);
    return value;
}

function options(value, path) {
    const input = object(value, path);
    for (const key of Object.keys(input)) {
        if (!BOOLEANS.includes(key) && !Object.hasOwn(NUMBERS, key))
            throw new Error(`${path}.${key} is unknown`);
    }
    for (const key of BOOLEANS) {
        if (key in input && typeof input[key] !== 'boolean')
            throw new Error(`${path}.${key} must be a boolean`);
    }
    for (const [key, [min, max]] of Object.entries(NUMBERS)) {
        if (!(key in input))
            continue;
        const n = input[key];
        if (typeof n !== 'number' || !Number.isFinite(n) || n < min || n > max ||
            (key !== 'smoothing' && !Number.isInteger(n)))
            throw new Error(`${path}.${key} must be ${key === 'smoothing' ? 'a number' : 'an integer'} in ${min}..${max}`);
    }
    return input;
}

export function normalizeId(id) {
    return id.trim().replace(/\.desktop$/i, '').toLowerCase();
}

/** Validate the whole document before replacing the last valid rules. */
export function parseRules(text) {
    const input = object(JSON.parse(text), 'config');
    for (const key of Object.keys(input))
        if (key !== 'defaults' && key !== 'rules') throw new Error(`config.${key} is unknown`);
    const defaults = {...DEFAULTS, ...options(input.defaults ?? {}, 'defaults')};
    if (!Array.isArray(input.rules)) throw new Error('rules must be an array');
    const rules = input.rules.map((value, i) => {
        const entry = object(value, `rules[${i}]`);
        const {match, ...overrides} = entry;
        if (!Array.isArray(match) || !match.length ||
            match.some(id => typeof id !== 'string' || !normalizeId(id)))
            throw new Error(`rules[${i}].match must be a nonempty array of app identifiers`);
        return {...defaults, ...options(overrides, `rules[${i}]`), match: match.map(normalizeId)};
    });
    return {defaults, rules};
}

/** First matching rule wins, including a disabled rule. */
export function selectRule({rules}, identifiers) {
    const ids = new Set(identifiers.map(normalizeId));
    return rules.find(rule => rule.match.some(id => id === '*' || ids.has(id))) ?? null;
}

export function decoration(rule, maximized, fullscreen, defaults = DEFAULTS) {
    // Fullscreen windows can still have both maximization flags set.
    if (maximized && !fullscreen && !rule?.enabled)
        rule = defaults;
    if (!rule?.enabled || (fullscreen ? !rule.fullscreen : maximized && !rule.maximized))
        return null;
    const radius = rule.corners ? rule.radius : 0;
    const strength = rule.shadow && !maximized && !fullscreen ? rule.shadowStrength / 100 : 0;
    return radius || strength ? {radius, smoothing: rule.smoothing, strength} : null;
}
