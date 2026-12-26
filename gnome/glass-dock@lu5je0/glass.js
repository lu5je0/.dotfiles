import Clutter from 'gi://Clutter';
import Cogl from 'gi://Cogl';
import GObject from 'gi://GObject';

import {overlaps} from './model.js';

// A cropped live texture of the desktop below the chrome. Coordinates in the
// shader are logical pixels, so the optical profile survives fractional scale.
// Clutter uses nearest filtering at integer scales. Interpolate the kernel
// by one texture pixel, not one logical point, to avoid alternating columns
// on a Retina-size texture. At fractional scales the GPU can combine pairs.
const weights1x = [0.310, 0.158, 0.080, 0.058, 0.049];
const weights2x = [0.220, 0.110, 0.065, 0.055, 0.044, 0.029, 0.030, 0.025, 0.032];

// Emit constant offsets so both passes use the same normalized profile.
function kernel(weights, interpolate) {
    const at = i => (weights[Math.abs(i)] ?? 0).toFixed(3);
    const terms = [];
    for (let i = 1 - weights.length; i < weights.length + Number(interpolate); i++) {
        const w = interpolate ? `mix(${at(i)}, ${at(i - 1)}, f)` : at(i);
        terms.push(`tap(origin + ${i}.0 * axis) * ${w}`);
    }
    return terms.join(' +\n        ');
}

// A bilinear lookup between texels a and b gives their weighted average.
function pairedKernel(weights) {
    const terms = [`tap(p) * ${weights[0]}`];
    for (let i = 1; i < weights.length; i += 2) {
        const sum = weights[i] + weights[i + 1];
        const offset = ((i + weights[i + 1] / sum) / 2).toFixed(4);
        terms.push(`(tap(p - ${offset} * axis) + tap(p + ${offset} * axis)) * ${sum.toFixed(3)}`);
    }
    return terms.join(' +\n        ');
}

const sampling = `
    uniform vec4 pane;
    uniform float sampleStep;
    vec3 tap(vec2 p) {
        // Clutter 51 pads the leading edges by two points, trailing by one.
        float edge = sampleStep == 1.0 ? 0.5 : 0.25;
        vec2 coord = (clamp(p, vec2(edge), pane.xy - edge) + 2.0) / (pane.xy + 3.0);
        return texture2D(cogl_sampler0, coord).rgb;
    }
    vec3 linearBlur(vec2 p, vec2 axis) {
        return ${pairedKernel(weights2x)};
    }
`;

const coordinates = `
    vec2 p = cogl_tex_coord_in[0].xy * (pane.xy + 3.0) - 2.0;
    vec2 along = pane.z > 0.5 ? vec2(0.0, 1.0) : vec2(1.0, 0.0);
`;

// First blur along the Dock. Both components of the refracted ray must
// come from the same point on the lens, especially in a curved corner.
const blur = Cogl.Snippet.new(Cogl.SnippetHook.FRAGMENT, sampling, coordinates + `
    vec2 origin = p;
    vec2 axis = along;
    vec3 rgb;
    if (sampleStep == 0.0) {
        rgb = linearBlur(p, along);
    } else if (sampleStep == 1.0) {
        rgb = ${kernel(weights1x, false)};
    } else {
        axis *= 0.5;
        rgb = ${kernel(weights2x, false)};
    }
    cogl_color_out = vec4(rgb, 1.0) * cogl_color_in;
`);

const lens = Cogl.Snippet.new(Cogl.SnippetHook.FRAGMENT, sampling + `
    uniform float bend;
    uniform vec2 inset;
    uniform vec2 offset;
    uniform vec3 bars;
    vec3 filterAxis(vec2 origin, vec2 axis, float delta, float stepSize) {
        float f = fract(delta / stepSize);
        origin += (delta - f * stepSize) * axis;
        axis *= stepSize;
        if (stepSize > 0.9)
            return ${kernel(weights1x, true)};
        return ${kernel(weights2x, true)};
    }
`, coordinates + `
    vec2 center = p - pane.xy * 0.5;
    vec2 halfSize = pane.xy * 0.5 - inset;
    // Approximate the smooth shoulder of the reference corner and its
    // normal. Only the silhouette needs the subpixel correction at tangency.
    float cornerRadius = pane.w * 0.319;
    vec2 q = abs(center) - halfSize + cornerRadius;
    vec2 corner = max(q, 0.0);
    vec2 n = q.x > q.y ? vec2(1.0,0.0) : vec2(0.0,1.0);
    float radius = length(corner);
    float diagonal = 0.0;
    if (radius > 0.0001) {
        n = corner / radius;
        diagonal = n.x * n.x * n.y * n.y;
        radius *= 1.0 - 0.214 * diagonal;
    }
    float depth = cornerRadius - radius - min(0.0, max(q.x, q.y));
    float shoulder = abs(min(q.x, q.y) / cornerRadius - 0.08);
    float dist = depth - 0.011 * cornerRadius * (1.0 - smoothstep(0.0, 0.45, shoulder));
    n *= sign(center);
    // Measured from a white step moving under a 54 pt Dock.
    float scale = clamp(pane.w / 54.0, 0.1, 1.0);
    float u = 1.0 - clamp(depth / (12.5 * scale), 0.0, 1.0);
    // The folded highlight turns towards the diagonal near the outer rim.
    // Leave the straight-edge profile untouched.
    if (diagonal > 0.0) {
        float turn = mix(-0.46, 0.70, smoothstep(0.35, 0.55, u));
        n = normalize(n * (1.0 + turn * n.yx * n.yx));
    }
    float slope = u * u;
    float peak = (u - 0.37) / 0.235;
    float band = max(0.0, 1.0 - peak * peak);
    float displacement = slope * (37.56 + u * (-60.88 + u * 47.81)) - 0.485 * band * band;
    displacement *= 1.0 + 0.177 * diagonal;
    vec2 ray = -n * (bend * scale * displacement);
    vec2 samplePos = p + offset;
    vec3 rgb;
    if (sampleStep == 0.0) {
        rgb = linearBlur(samplePos + ray, along.yx);
    } else {
        float shift = dot(ray, along);
        float across = dot(ray, along.yx);
        float f = fract(shift / sampleStep);
        vec2 origin = samplePos + (shift - f * sampleStep) * along;
        rgb = filterAxis(origin, along.yx, across, sampleStep);
        // Only the two ends have a non-zero displacement along the Dock.
        if (f > 0.0)
            rgb = mix(rgb, filterAxis(origin + sampleStep * along, along.yx, across, sampleStep), f);
    }

    // The clear centre maps neutral black/white to 38/229 and boosts chroma.
    const vec3 luma = vec3(0.2126, 0.7152, 0.0722);
    float luminance = dot(rgb, luma);
    vec3 tint = clamp(vec3(0.15 - 0.50 * luminance) + 1.25 * rgb, 0.0, 1.0);

    // Symmetric highlights fade inward from the two short ends. The long
    // sides pick up a fine reflection only across a contrast boundary.
    float end = dot(halfSize - abs(center), along);
    float crossPos = dot(abs(center), along.yx) * 2.0 / pane.w;
    float cap = (1.0 - smoothstep(0.0, 1.0, crossPos) * 0.75) *
                (1.0 - smoothstep(0.0, 0.44 * pane.w, end));
    float light = 0.116 * slope * slope * slope + 0.21 * (1.0 - smoothstep(0.28, 1.21, dist));
    light += max(0.0, 0.175 - luminance) * 0.5 * max(0.0, 1.0 - 1.33 * dist);
    tint += cap * light * (vec3(1.0) + 2.0 * (rgb - luminance));
    float aa = max(0.16, fwidth(dist));
    float cover = clamp(0.5 + dist / aa, 0.0, 1.0);
    float outline = clamp(0.5 + (dist + 0.5) / aa, 0.0, 1.0) - cover;
    if (dist < 1.25) {
        float ambient = dot(tap(samplePos), luma);
        tint += max(0.0, ambient - luminance) * (1.0 - smoothstep(0.1, 1.15, dist)) * 0.115;
        outline *= (0.74 - 0.37 * ambient) * (1.0 - cap) * (1.0 - 1.95 * diagonal * ambient);
    }
    // Measured on the composited glass: subtract 57 per channel, independent
    // of background brightness. Keep icons and magnification above the bars.
    vec2 local = pane.z > 0.5 ? p.yx : p.xy;
    vec2 delta = abs(local.xx - bars.xy);
    if (min(delta.x, delta.y) < bars.z && abs(local.y - pane.w * 0.5) < pane.w * 0.5 - 7.0)
        tint = max(vec3(0.0), tint - 57.0 / 255.0);
    cogl_color_out = vec4(clamp(tint, 0.0, 1.0) * cover, cover + outline) * cogl_color_in;
`);

// Clutter forwards every descendant redraw to a clone of window_group, even
// when the clip excludes the damaged window. Clone the contributing layers
// separately so movement elsewhere leaves both filter textures intact.
class Backdrop {
    constructor(parent) {
        this.actor = new Clutter.Actor({layout_manager: new Clutter.FixedLayout()});
        parent.add_child(this.actor);
        this.layers = new Map();
        global.window_group.connectObject(
            'child-added', (_group, actor) => this._watch(actor),
            'child-removed', (_group, actor) => this._remove(actor), this.actor);
        global.display.connectObject('restacked', () => this._order(), GObject.ConnectFlags.AFTER, this.actor);
        for (const actor of global.window_group.get_children())
            this._watch(actor);
    }

    _watch(actor) {
        const update = () => this._update(actor);
        this.layers.set(actor, null);
        actor.connectObject('notify::visible', update, 'notify::allocation', update,
            'notify::transform', update, 'notify::pivot-point', update,
            'notify::scale-x', update, 'notify::scale-y', update,
            'notify::translation-x', update, 'notify::translation-y', update,
            'notify::rotation-angle-x', update, 'notify::rotation-angle-y', update,
            'notify::rotation-angle-z', update, this.actor);
        const win = actor.meta_window;
        if (win) {
            // Attach before layout on entry. The allocation notification will
            // supply the final transform and release the layer on exit.
            const entering = () => {
                if (this.area && !this.layers.get(actor) && actor.visible &&
                    overlaps(this.preload, win.get_buffer_rect()))
                    this._add(actor);
            };
            win.connectObject('position-changed', entering, 'size-changed', entering, this.actor);
        }
        update();
    }

    _remove(actor) {
        actor.disconnectObject(this.actor);
        actor.meta_window?.disconnectObject(this.actor);
        this.layers.get(actor)?.destroy();
        this.layers.delete(actor);
    }

    _intersects(actor) {
        // Non-window layers include the wallpaper and Stage Manager. Their
        // children can paint outside the allocation of the layer itself.
        if (!actor.meta_window || overlaps(this.preload, actor.meta_window.get_buffer_rect()))
            return true;
        // The transformed paint box already contains shadows and sampling
        // fringes. Padding it again can attach a clone mid-allocation just
        // outside the area that was checked before layout.
        const [ok, box] = actor.get_paint_box();
        return ok && overlaps(this.area, {x: box.x1, y: box.y1,
            width: box.x2 - box.x1, height: box.y2 - box.y1});
    }

    _update(actor) {
        if (!this.area)
            return;
        const clone = this.layers.get(actor);
        if (!actor.visible || !this._intersects(actor)) {
            if (clone) {
                this.layers.set(actor, null);
                clone.destroy();
            }
            return;
        }
        if (clone)
            clone.set_transform(actor.get_transform());
        else
            this._add(actor);
    }

    _add(actor) {
        // get_transform() includes the allocation origin, pivot and animation.
        const layer = new Clutter.Clone({source: actor, transform: actor.get_transform()});
        layer.add_constraint(new Clutter.BindConstraint({source: actor, coordinate: Clutter.BindCoordinate.SIZE}));
        actor.bind_property('opacity', layer, 'opacity', GObject.BindingFlags.SYNC_CREATE);
        this.layers.set(actor, layer);
        this.actor.add_child(layer);
        this._order();
    }

    _order() {
        let i = 0;
        for (const actor of global.window_group.get_children()) {
            const layer = this.layers.get(actor);
            if (!layer)
                continue;
            if (this.actor.get_child_at_index(i) !== layer)
                this.actor.set_child_at_index(layer, i);
            i++;
        }
    }

    follow(x, y, {width, height}) {
        if (this.area?.x === x && this.area.y === y &&
            this.area.width === width && this.area.height === height)
            return;
        this.area = {x, y, width, height};
        // Preload the same 24 logical pixels used by Window Decorations for shadows.
        const pad = 24;
        this.preload = {x: x - pad, y: y - pad, width: width + 2 * pad, height: height + 2 * pad};
        this.actor.set_position(-x, -y);
        for (const actor of this.layers.keys())
            this._update(actor);
    }
}

export class Glass {
    constructor(parent) {
        // Animate bounds independently of the cached textures. Only the source
        // is clipped so the lens can paint its half-point outline in the padding.
        this.bounds = new Clutter.Actor();
        this.surface = new Clutter.Actor();
        this.source = new Clutter.Actor({clip_to_allocation: true});
        this.backdrop = new Backdrop(this.source);
        this.surface.add_child(this.source);
        this.filter = Clutter.ShaderEffect.new_with_snippet(blur);
        this.source.add_effect_with_name('glass-blur', this.filter);
        this.effect = Clutter.ShaderEffect.new_with_snippet(lens);
        this.surface.add_effect_with_name('glass-lens', this.effect);
        parent.add_child(this.bounds);
        parent.add_child(this.surface);
        this.bounds.connect('notify::width', () => this._mask());
        this.bounds.connect('notify::height', () => this._mask());
    }

    _mask() {
        if (!this.size)
            return;
        const inset = [
            (this.size.width - this.bounds.width) / 2,
            (this.size.height - this.bounds.height) / 2,
        ];
        this.effect.set_uniform_float('inset', 2, inset);
        this.surface.queue_redraw();
    }

    follow(parent) {
        if (!this.size)
            return;
        const {translation_x: tx, translation_y: ty} = parent;
        // Stop moving the source at the monitor edge. Beyond the margin,
        // slide over the same texture without sampling an adjacent monitor.
        const {margin} = this.frame;
        const x = Math.max(-margin, Math.min(margin, Math.round(tx)));
        const y = Math.max(-margin, Math.min(margin, Math.round(ty)));
        this.backdrop.follow(parent.x + x + this.surface.x, parent.y + y + this.surface.y, this.size);
        // Refract at the exact screen position, including fractional motion.
        if (this.offsetX !== tx - x || this.offsetY !== ty - y) {
            this.offsetX = tx - x;
            this.offsetY = ty - y;
            this.effect.set_uniform_float('offset', 2, [this.offsetX, this.offsetY]);
        }
    }

    expand(extra) {
        const {width, height, vertical} = this.frame;
        const distance = Math.min(this.pad, Math.ceil(extra));
        if (distance === this.distance)
            return;
        this.distance = distance;
        const dx = vertical ? 0 : distance;
        const dy = vertical ? distance : 0;
        this.bounds.ease({x: -dx, y: -dy, width: width + 2 * dx, height: height + 2 * dy,
            duration: 155, mode: Clutter.AnimationMode.EASE_OUT_CUBIC});
    }

    layout(frame, refract, magnify) {
        const {width, height, depth, vertical, size} = frame;
        // A zero step selects Clutter's linear sampler at fractional scales.
        const sampleStep = Number.isInteger(frame.scale) ? 1 / Math.min(2, frame.scale) : 0;
        if (sampleStep !== this.sampleStep) {
            this.sampleStep = sampleStep;
            this.filter.set_uniform_float('sampleStep', 1, [sampleStep]);
            this.effect.set_uniform_float('sampleStep', 1, [sampleStep]);
            this.source.queue_redraw();
        }
        // Allocate the maximum optical area once. Animate the visible edge
        // in the shader instead of reallocating textures on every hover frame.
        const pad = magnify ? Math.ceil(size * 1.06) : 0;
        // The boundary between favourites and running apps can move without
        // changing the Dock's size. Update it even when reusing the texture.
        const [apps, folders] = frame.dividers;
        const bars = [apps ? apps.center + pad : -2, folders ? folders.center + pad : -2,
            (apps?.thickness ?? 0) / 2];
        if (bars.some((value, i) => value !== this.bars?.[i])) {
            this.bars = bars;
            this.effect.set_uniform_float('bars', 3, bars);
            this.surface.queue_redraw();
        }
        if (refract !== this.refract) {
            this.refract = refract;
            this.effect.set_uniform_float('bend', 1, [refract ? 1 : 0]);
            this.surface.queue_redraw();
        }
        this.follow(this.surface.get_parent());
        if (this.frame?.width === width && this.frame.height === height &&
            this.frame.vertical === vertical && this.pad === pad)
            return;
        this.pad = pad;
        this.frame = frame;
        this.distance = 0;
        this.bounds.remove_all_transitions();
        this.bounds.set_position(0, 0);
        this.bounds.set_size(width, height);
        const dx = vertical ? 0 : pad;
        const dy = vertical ? pad : 0;
        this.size = {width: width + 2 * dx, height: height + 2 * dy};
        this.source.set_size(this.size.width, this.size.height);
        const pane = [this.size.width, this.size.height, vertical ? 1 : 0, depth];
        this.filter.set_uniform_float('pane', 4, pane);
        this.surface.set_size(this.size.width, this.size.height);
        this.surface.set_position(-dx, -dy);
        this.follow(this.surface.get_parent());
        this.effect.set_uniform_float('pane', 4, pane);
        this._mask();
    }
}
