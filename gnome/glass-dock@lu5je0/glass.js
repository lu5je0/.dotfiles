import Clutter from 'gi://Clutter';
import Cogl from 'gi://Cogl';
import St from 'gi://St';

// A cropped live texture of the desktop below the chrome. Coordinates in the
// shader are logical pixels, so the optical profile survives fractional scale.
// Clutter uses nearest sampling on integer-scale offscreen textures.
// Interpolate the weights of two neighbouring Gaussian kernels instead
// of asking the driver to interpolate fractional texture coordinates.
const sampling = `
    uniform vec4 pane;
    uniform float bend;
    uniform vec2 inset;
    vec3 tap(vec2 p) {
        // Clutter 51 pads the leading edges by two pixels, trailing by one.
        vec2 coord = (clamp(p, vec2(0.5), pane.xy - 0.5) + 2.0) / (pane.xy + 3.0);
        return texture2D(cogl_sampler0, coord).rgb;
    }
    vec3 filterAxis(vec2 p, vec2 axis, float delta) {
        float f = fract(delta);
        vec2 a = p + floor(delta) * axis;
        return tap(a - 3.0 * axis) * (0.052 * (1.0 - f)) +
               tap(a - 2.0 * axis) * mix(0.117, 0.052, f) +
               tap(a - axis)       * mix(0.206, 0.117, f) +
               tap(a)              * mix(0.250, 0.206, f) +
               tap(a + axis)       * mix(0.206, 0.250, f) +
               tap(a + 2.0 * axis) * mix(0.117, 0.206, f) +
               tap(a + 3.0 * axis) * mix(0.052, 0.117, f) +
               tap(a + 4.0 * axis) * (0.052 * f);
    }
`;

// Fit to the position of a white step moving under a 54 pt Dock.
// The outer rim folds the image back, then joins the flat centre at zero slope.
const profile = `
    vec2 p = cogl_tex_coord_in[0].xy * (pane.xy + 3.0) - 2.0;
    vec2 center = p - pane.xy * 0.5;
    vec2 q = abs(center) - pane.xy * 0.5 + inset + pane.z;
    vec2 corner = max(q, 0.0);
    float dist = pane.z - length(corner) - min(0.0, max(q.x, q.y));
    vec2 n = q.x > q.y ? vec2(1.0,0.0) : vec2(0.0,1.0);
    if (dot(corner,corner) > 0.00001)
        n = normalize(corner);
    n *= sign(center);
    float scale = clamp(pane.z / 15.0, 0.1, 1.0);
    float u = 1.0 - clamp(dist / (12.5 * scale), 0.0, 1.0);
    float slope = u * u;
    float displacement = slope * (34.37 + u * (-53.44 + u * 43.47));
    vec2 ray = -n * (bend * scale * displacement);
`;
const horizontal = Cogl.Snippet.new(Cogl.SnippetHook.FRAGMENT, sampling, profile + `
    cogl_color_out = vec4(filterAxis(p, vec2(1.0, 0.0), ray.x), 1.0) * cogl_color_in;
`);

const lens = Cogl.Snippet.new(Cogl.SnippetHook.FRAGMENT, sampling + `
    uniform vec4 bars;
`, profile + `
    float aa = max(0.16, fwidth(dist));
    float cover = smoothstep(-0.55 * aa, 0.55 * aa, dist);
    vec3 rgb = filterAxis(p, vec2(0.0, 1.0), ray.y);

    // Neutral surfaces on the reference display map black to about 38
    // and white to 230. Preserve saturation behind the clear centre.
    float luminance = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
    vec3 tint = vec3(0.15 + 0.75 * luminance) + 1.11 * (rgb - luminance);
    float facing = dot(n, normalize(vec2(-0.52, -0.86)));
    float rim = 1.0 - smoothstep(0.32, 0.98 + aa * 0.44, dist);
    float edge = pow(max(facing, 0.0), 3.0) + pow(max(-facing,0.0), 7.0) * 0.53;
    float glint = 0.025 * slope + rim * (0.13 + 0.42 * edge);
    tint = mix(clamp(tint, 0.0, 1.0), vec3(1.0), glint);
    tint *= 1.0 - 0.145 * rim * (1.0 - edge) - 0.022 * slope;
    // Measured on the composited glass: subtract 57 per channel, independent
    // of background brightness. Keep icons and magnification above the bars.
    vec2 local = bars.w > 0.5 ? p.yx : p.xy;
    vec2 delta = abs(local.xx - bars.xy);
    if (min(delta.x, delta.y) < bars.z && abs(local.y - pane.w * 0.5) < pane.w * 0.5 - 7.0)
        tint = max(vec3(0.0), tint - 57.0 / 255.0);
    cogl_color_out = vec4(tint, 1.0) * cover * cogl_color_in;
`);

export class Glass {
    constructor(parent) {
        this.shadow = new St.Widget();
        this.surface = new Clutter.Actor({clip_to_allocation: true});
        // The window group excludes this extension and other shell chrome.
        // Never clone uiGroup, which would recurse through the Dock itself.
        this.backdrop = new Clutter.Clone({source: global.window_group});
        this.source = new Clutter.Actor({clip_to_allocation: true});
        this.source.add_child(this.backdrop);
        this.surface.add_child(this.source);
        this.filter = Clutter.ShaderEffect.new_with_snippet(horizontal);
        this.source.add_effect_with_name('glass-horizontal', this.filter);
        this.effect = Clutter.ShaderEffect.new_with_snippet(lens);
        this.surface.add_effect_with_name('glass-lens', this.effect);
        parent.add_child(this.shadow);
        parent.add_child(this.surface);
        this.shadow.connect('notify::width', () => this._mask());
        this.shadow.connect('notify::height', () => this._mask());
    }

    _mask() {
        if (!this.size)
            return;
        const inset = [
            (this.size.width - this.shadow.width) / 2,
            (this.size.height - this.shadow.height) / 2,
        ];
        this.filter.set_uniform_float('inset', 2, inset);
        this.effect.set_uniform_float('inset', 2, inset);
        this.source.queue_redraw();
    }

    follow(parent) {
        this.backdrop.set_position(-parent.x - Math.round(parent.translation_x) - this.surface.x,
            -parent.y - Math.round(parent.translation_y) - this.surface.y);
    }

    expand(extra) {
        const {width, height, vertical} = this.frame;
        const distance = Math.min(this.pad, Math.ceil(extra));
        if (distance === this.distance)
            return;
        this.distance = distance;
        const dx = vertical ? 0 : distance;
        const dy = vertical ? distance : 0;
        this.shadow.ease({x: -dx, y: -dy, width: width + 2 * dx, height: height + 2 * dy,
            duration: 155, mode: Clutter.AnimationMode.EASE_OUT_CUBIC});
    }

    layout(frame, refract, magnify) {
        const {width, height, depth, vertical, size} = frame;
        const radius = Math.round(depth * 0.29);
        // Allocate the maximum optical area once. Animate the visible edge
        // in the shader instead of reallocating textures on every hover frame.
        const pad = magnify ? Math.ceil(size * 1.06) : 0;
        // The boundary between favourites and running apps can move without
        // changing the Dock's size. Update it even when reusing the texture.
        const [apps, folders] = frame.dividers;
        const bars = [apps ? apps.center + pad : -2, folders ? folders.center + pad : -2,
            (apps?.thickness ?? 0) / 2, vertical ? 1 : 0];
        if (bars.some((value, i) => value !== this.bars?.[i])) {
            this.bars = bars;
            this.effect.set_uniform_float('bars', 4, bars);
            this.surface.queue_redraw();
        }
        if (refract !== this.refract) {
            this.refract = refract;
            this.filter.set_uniform_float('bend', 1, [refract ? 1 : 0]);
            this.effect.set_uniform_float('bend', 1, [refract ? 1 : 0]);
            this.source.queue_redraw();
        }
        this.follow(this.surface.get_parent());
        if (this.frame?.width === width && this.frame.height === height &&
            this.frame.vertical === vertical && this.pad === pad)
            return;
        this.pad = pad;
        this.frame = frame;
        this.distance = 0;
        this.shadow.remove_all_transitions();
        this.shadow.set_position(0, 0);
        this.shadow.set_size(width, height);
        this.shadow.style = `border-radius: ${radius}px; background-color: rgba(110,115,125,0.12);
            box-shadow: 0 2px 7px 0 rgba(0,0,0,0.075);`;
        const dx = vertical ? 0 : pad;
        const dy = vertical ? pad : 0;
        this.size = {width: width + 2 * dx, height: height + 2 * dy};
        this.source.set_size(this.size.width, this.size.height);
        this.filter.set_uniform_float('pane', 4, [this.size.width, this.size.height, radius, depth]);
        this.surface.set_size(this.size.width, this.size.height);
        this.surface.set_position(-dx, -dy);
        this.follow(this.surface.get_parent());
        this.effect.set_uniform_float('pane', 4, [this.size.width, this.size.height, radius, depth]);
        this._mask();
    }
}
