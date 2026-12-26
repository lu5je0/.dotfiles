import Clutter from 'gi://Clutter';
import Cogl from 'gi://Cogl';
import GObject from 'gi://GObject';

import * as Main from 'resource:///org/gnome/shell/ui/main.js';

const MARGIN = 24;
const DECLARATIONS = `
uniform vec2 surface;
uniform vec4 frame;
uniform vec4 style;
uniform float opacity;
uniform vec4 shadowProfile;

// Signed distance in window-local logical pixels. Only curve the corner
// squares so straight edges and text inside the window stay untouched.
float edgeDistance(vec2 point, vec2 extent, float radius, float power) {
    vec2 d = abs(point) - extent;
    if (max(d.x, d.y) > 0.0 && radius == 0.0)
        return length(max(d, 0.0));
    vec2 q = d + radius;
    if (min(q.x, q.y) <= 0.0)
        return max(d.x, d.y);
    vec2 z = pow(q, vec2(power));
    return pow(z.x + z.y, 1.0 / power) - radius;
}
`;

const FRAGMENT = `
    vec2 p = cogl_tex_coord_in[0].xy * surface - frame.xy;
    float distance = edgeDistance(p, frame.zw, style.x, style.y);
    float aa = max(0.001, fwidth(distance));
    float coverage = 1.0 - smoothstep(-0.5 * aa, 0.5 * aa, distance);
    vec4 color = cogl_color_out * coverage;
    if (style.z > 0.0 && coverage < 1.0) {
        // Fit Chrome's Wayland shadow separately from its one-pixel outline.
        float d = edgeDistance(p - vec2(0.0, style.w), frame.zw, style.x, 2.0) - 0.5 * aa;
        float falloff = d * (shadowProfile.y + shadowProfile.z * d * d);
        float shadow = shadowProfile.x / (1.0 + exp(falloff));
        float line = shadowProfile.w * clamp(1.5 - distance / aa, 0.0, 1.0);
        color.a += min(1.0, style.z * (shadow + line * (1.0 - shadow))) * (1.0 - coverage);
    }
    cogl_color_out = color * opacity;
`;

function box(x1, y1, x2, y2) {
    return new Clutter.ActorBox({x1, y1, x2, y2});
}

// A Wayland title bar can be a subsurface above the main buffer (e.g. kitty).
// Keep the entire visible frame, including its negative local coordinates.
function localFrame(actor) {
    const win = actor.meta_window;
    const frame = win.get_frame_rect();
    const buffer = win.get_buffer_rect();
    return {x: frame.x - buffer.x, y: frame.y - buffer.y,
        width: frame.width, height: frame.height};
}

function makeTarget(context, width, height, scale) {
    // Clutter's generic offscreen effect rounds fractional scale up to an
    // integer. Use the stage view density to avoid resampling text twice.
    // Reserve a texel for a window whose origin falls between physical pixels.
    const pw = Math.ceil(width * scale) + 1;
    const ph = Math.ceil(height * scale) + 1;
    const texture = Cogl.Texture2D.new_with_size(context, pw, ph);
    texture.set_auto_mipmap(false);
    const buffer = Cogl.Offscreen.new_with_texture(texture);
    buffer.allocate();
    buffer.set_viewport(0, 0, pw, ph);
    const pipeline = Cogl.Pipeline.new(context);
    pipeline.set_layer_texture(0, texture);
    pipeline.set_layer_wrap_mode(0, Cogl.PipelineWrapMode.CLAMP_TO_EDGE);
    // Both passes sample the same full-resolution texture.
    const content = pipeline.copy();
    pipeline.add_snippet(Cogl.Snippet.new(Cogl.SnippetHook.FRAGMENT, DECLARATIONS, FRAGMENT));
    return {buffer, pipeline, content, width, height, scale, sw: pw / scale, sh: ph / scale};
}

// GTypes live for the lifetime of Shell. Keep the vfunc bridge registered
// once and bind the current renderer to each new effect instance.
const typeName = 'Lu5je0WindowFrameEffect';
const frameType = GObject.type_from_name(typeName) ?? GObject.registerClass({
    GTypeName: typeName,
}, class WindowEffect extends Clutter.Effect {
    vfunc_modify_paint_volume(volume) {
        const actor = this.get_actor();
        if (actor) {
            const {x, y, width, height} = localFrame(actor);
            const pad = this.style?.strength ? MARGIN : 0;
            volume.union_box(box(x - pad, y - pad, x + width + pad, y + height + pad));
        }
        return true;
    }

    vfunc_paint(node, paintContext, flags) {
        const actor = this.get_actor();
        if (!this.failed && actor.width > 0 && actor.height > 0 &&
            !(flags & Clutter.EffectPaintFlags.BYPASS_EFFECT)) {
            try {
                this._draw(actor, node, paintContext, flags);
                return;
            } catch (error) {
                this.failed = true;
                console.error('[WindowDecorations] Cannot render this window', error);
            }
        }
        node.add_child(Clutter.ActorNode.new(actor, -1));
    }
}).$gtype;

export function createWindowEffect() {
    const effect = GObject.Object.new(frameType, {});
    effect.shadowMargin = MARGIN;
    effect._draw = draw;
    return effect;
}

function draw(actor, node, paintContext, flags) {
    const {x, y, width, height} = localFrame(actor);
    const views = actor.peek_stage_views() ?? [];
    const view = views.reduce((best, v) => !best || v.get_scale() > best.get_scale() ? v : best, null);
    const scale = view?.get_scale() ?? this.target?.scale ?? actor.get_resource_scale();
    let dirty = flags & Clutter.EffectPaintFlags.ACTOR_DIRTY;
    if (this.target?.width !== width || this.target.height !== height || this.target.scale !== scale) {
        this.target = makeTarget(paintContext.get_framebuffer().get_context(), width, height, scale);
        dirty = true;
    }
    const {buffer, pipeline, sw, sh} = this.target;
    const layout = view?.layout;
    const phase = value => value - Math.floor(value * scale) / scale;
    const dx = phase(actor.x + x - (layout?.x ?? 0));
    const dy = phase(actor.y + y - (layout?.y ?? 0));
    const left = x - dx;
    const top = y - dy;
    if (this.target.left !== left || this.target.top !== top) {
        buffer.orthographic(left, top, left + sw, top + sh, -1, 1);
        Object.assign(this.target, {left, top});
        dirty = true;
    }
    const {radius, smoothing, strength} = this.style;
    const focused = actor.meta_window.has_focus();
    const maximized = actor.meta_window.is_maximized();
    const opacity = actor.get_paint_opacity();
    const uniform = (name, values) =>
        pipeline.set_uniform_float(pipeline.get_uniform_location(name), values.length, 1, values);
    uniform('surface', [sw, sh]);
    uniform('frame', [width / 2 + dx, height / 2 + dy, width / 2, height / 2]);
    uniform('style', [Math.min(radius, width / 2, height / 2), 2 + 2 * smoothing,
        strength * (maximized ? 0.45 : 1), focused ? 3 : 2]);
    // Penumbra opacity, linear and cubic falloff, outline opacity.
    uniform('shadowProfile', focused
        ? [0.542, 0.312, 0.00113, 0.224]
        : [0.286, 0.48, 0.006, 0.18]);
    uniform('opacity', [opacity / 255]);

    const layer = dirty ? Clutter.LayerNode.new_to_framebuffer(buffer, pipeline)
        : Clutter.PipelineNode.new(pipeline);
    if (dirty)
        layer.add_child(Clutter.ActorNode.new(actor, 255));
    const pad = strength ? MARGIN : 0;
    let x1 = -pad, y1 = -pad, x2 = width + pad, y2 = height + pad;
    // Only cast into the space reserved for the panel or Dock. Do not
    // spill over a shared monitor edge onto an adjacent desktop.
    const monitor = maximized && pad && Main.layoutManager.monitors[actor.meta_window.get_monitor()];
    if (monitor) {
        const frame = actor.meta_window.get_frame_rect();
        x1 = -Math.min(pad, Math.max(0, frame.x - monitor.x));
        y1 = -Math.min(pad, Math.max(0, frame.y - monitor.y));
        x2 = Math.min(x2, Math.max(width, monitor.x + monitor.width - frame.x));
        y2 = Math.min(y2, Math.max(height, monitor.y + monitor.height - frame.y));
    }
    const rect = (target, x1, y1, x2, y2) =>
        target.add_texture_rectangle(box(x + x1, y + y1, x + x2, y + y2),
            (dx + x1) / sw, (dy + y1) / sh, (dx + x2) / sw, (dy + y2) / sh);
    // Leave the antialiasing fringe and all corners in the decorated border.
    const inset = radius + 2;
    const right = width - inset;
    const bottom = height - inset;
    node.add_child(layer);
    if (opacity !== 255 || right <= inset || bottom <= inset) {
        rect(layer, x1, y1, x2, y2);
        return;
    }
    rect(layer, x1, y1, x2, inset);
    rect(layer, x1, bottom, x2, y2);
    rect(layer, x1, inset, inset, bottom);
    rect(layer, right, inset, x2, bottom);
    const content = Clutter.PipelineNode.new(this.target.content);
    rect(content, inset, inset, right, bottom);
    node.add_child(content);
}
