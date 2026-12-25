import Clutter from 'gi://Clutter';
import Cogl from 'gi://Cogl';
import Graphene from 'gi://Graphene';
import St from 'gi://St';

import {CARD_MS, FLIGHT_MS, cardMotion, cardRadius, flightFrame, flightProgress, hoverFrame, interpolate,
    liftProgress, pressedFrame, projection, pullFrame, pullOffset} from './model.js';

const Mode = Clutter.AnimationMode;
export const Motion = {
    park: {duration: FLIGHT_MS, mode: Mode.LINEAR},
    enter: {duration: FLIGHT_MS, mode: Mode.LINEAR},
    drop: {duration: FLIGHT_MS, mode: Mode.LINEAR},
    lift: {duration: 240, mode: Mode.LINEAR},
    rearrange: {duration: 220, mode: Mode.EASE_OUT_CUBIC},
    reveal: {duration: 240, mode: Mode.EASE_OUT_QUART},
    edgeReveal: {duration: 390, mode: Mode.EASE_OUT_QUART},
    edgeHide: {duration: 230, delay: 20, mode: Mode.EASE_IN_OUT_QUAD},
    uncover: {duration: 390, delay: 140, mode: Mode.EASE_OUT_QUART},
    hide: {duration: 190, mode: Mode.EASE_IN_OUT_CUBIC},
    hoverIn: {duration: CARD_MS, mode: Mode.LINEAR, curve: cardMotion.grow},
    hoverOut: {duration: CARD_MS, mode: Mode.LINEAR, curve: cardMotion.shrink},
    press: {duration: CARD_MS, mode: Mode.LINEAR, curve: cardMotion.press},
    release: {duration: CARD_MS, mode: Mode.LINEAR, curve: cardMotion.grow},
    badgeOut: {duration: 150, mode: Mode.EASE_OUT_QUART},
    shade: {duration: 120, mode: Mode.EASE_IN_OUT_SINE},
    badge: {duration: 190, delay: 90, mode: Mode.EASE_OUT_CUBIC},
    instant: {duration: 0, mode: Mode.EASE_OUT_CUBIC},
};

// Fraction of the unfinished response traversed over the next dt ms.
function remaining(curve, elapsed, dt) {
    const progress = curve(elapsed);
    return progress < 1 ? (curve(elapsed + dt) - progress) / (1 - progress) : 1;
}

// Mask the window and its shade together, before the perspective transform.
const corners = Cogl.Snippet.new(Cogl.SnippetHook.FRAGMENT, `
    uniform vec4 visibleFrame;
    uniform vec2 sourceSize;
    uniform vec4 card;

    vec4 sampleQuad(vec2 uv, vec2 dx, vec2 dy) {
        return 0.25 * (texture2D(cogl_sampler0, uv - dx - dy) +
                       texture2D(cogl_sampler0, uv + dx - dy) +
                       texture2D(cogl_sampler0, uv - dx + dy) +
                       texture2D(cogl_sampler0, uv + dx + dy));
    }
`, `
    vec2 uv = cogl_tex_coord_in[0].xy;
    // Follow the projected pixel footprint, including perspective skew.
    // Crossfade the sampling grids so shrinking text doesn't pop in flight.
    float scale = max(card.x / sourceSize.x, card.y / sourceSize.y);
    if (scale < 0.75) {
        vec2 dx = dFdx(uv) * 0.25;
        vec2 dy = dFdy(uv) * 0.25;
        vec4 filtered = vec4(0.0);
        float coarse = smoothstep(0.22, 0.35, scale);
        if (coarse > 0.0)
            filtered = sampleQuad(uv, dx, dy);
        if (coarse < 1.0) {
            vec4 fine = 0.25 * (sampleQuad(uv - dx - dy, dx * 0.5, dy * 0.5) +
                                sampleQuad(uv + dx - dy, dx * 0.5, dy * 0.5) +
                                sampleQuad(uv - dx + dy, dx * 0.5, dy * 0.5) +
                                sampleQuad(uv + dx + dy, dx * 0.5, dy * 0.5));
            filtered = mix(fine, filtered, coarse);
        }
        cogl_color_out = mix(filtered * cogl_color_in, cogl_color_out, smoothstep(0.5, 0.75, scale));
    }
    vec2 p = abs(uv - visibleFrame.xy) - visibleFrame.zw;
    vec2 q = p * card.xy + card.z;
    float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - card.z;
    float aa = max(0.001, fwidth(d));
    // Let the shadow follow the new contour within the client's margins.
    vec2 margin = min(uv, 1.0 - uv) * card.xy;
    float shadow = 0.23 * exp(-max(d, 0.0) * 0.55) * smoothstep(0.0, 3.0, min(margin.x, margin.y));
    // Keep most of the coverage ramp inside the quad, even with no client margins.
    cogl_color_out = mix(cogl_color_out, vec4(0.0, 0.0, 0.0, shadow),
        card.w * smoothstep(-1.2 * aa, 0.3 * aa, d));
`);

function makeClone(source, shade = null, content = null) {
    const {width, height} = source;
    const frame = source.meta_window.get_frame_rect();
    const buffer = source.meta_window.get_buffer_rect();
    const x = frame.x - buffer.x;
    const y = frame.y - buffer.y;
    // Preserve buffer coordinates for dragging, but include subsurfaces
    // outside that buffer (e.g. kitty's title bar) in the masked texture.
    const left = Math.min(0, x);
    const top = Math.min(0, y);
    const sw = Math.max(width, x + frame.width) - left;
    const sh = Math.max(height, y + frame.height) - top;
    const actor = new St.Widget({width, height, layout_manager: new Clutter.FixedLayout()});
    const surface = new St.Widget({x: left, y: top, width: sw, height: sh,
        clip_to_allocation: true, layout_manager: new Clutter.FixedLayout()});
    surface.add_child(content
        ? new Clutter.Actor({content, width, height, x: -left, y: -top})
        : new Clutter.Clone({source, x: -left, y: -top}));
    if (shade) {
        shade.set_position(x - left, y - top);
        shade.set_size(frame.width, frame.height);
        surface.add_child(shade);
    }
    actor.add_child(surface);
    // The surface is clipped to the client buffer, which may have no shadow
    // margins. Paint outside it while keeping the same projection and anchor.
    actor.addDragShadow = () => {
        const shadow = new St.Widget({
            x, y, width: frame.width, height: frame.height,
            style: 'border-radius: 12px; box-shadow: 0 8px 24px rgba(0,0,0,0.36);',
        });
        actor.insert_child_below(shadow, surface);
        return shadow;
    };
    const mask = Clutter.ShaderEffect.new_with_snippet(corners);
    mask.set_uniform_float('sourceSize', 2, [sw, sh]);
    mask.set_uniform_float('visibleFrame', 4, [
        (x - left + frame.width / 2) / sw, (y - top + frame.height / 2) / sh,
        frame.width / (2 * sw), frame.height / (2 * sh),
    ]);
    surface.add_effect_with_name('card-corners', mask);
    actor.updateCorners = target => {
        const sx = target.width / width;
        const sy = target.height / height;
        const radius = cardRadius(frame.width * sx, frame.height * sy);
        // Release the mask as the window expands, restoring its own shadow.
        const fade = Math.max(0, Math.min(1, (Math.max(sx, sy) - 0.7) / 0.3));
        mask.set_uniform_float('card', 4, [sw * sx, sh * sy, radius,
            1 - fade * fade * (3 - 2 * fade)]);
    };
    return actor;
}

function place(actor, frame) {
    actor.updateCorners(frame);
    const local = {...frame, x: frame.x - actor.x, y: frame.y - actor.y, horizon: frame.horizon - actor.y};
    const matrix = new Graphene.Matrix();
    matrix.init_from_float(projection(local, actor.width, actor.height));
    actor.set_transform(matrix);
}

export function bounds(actor) {
    const {x, y, width, height} = actor;
    return {x, y, width, height, tilt: 0, horizon: y + height / 2};
}

// Keep the same compositor surface from the card to the front of the stage.
export class Preview {
    constructor(view, actor) {
        this.source = actor;
        this.view = view;
        this.layer = view.layer;
        this.container = view.container;
        this.frame = bounds(actor);
        this._destroyId = actor.connect('destroy', () => {
            this._stop();
            this._clearIncoming();
            this.clone?.destroy();
            this.source = null;
        });
    }

    _stop() {
        this.timeline?.stop();
        this.timeline = null;
        this.hoverTimeline?.stop();
        this.hoverTimeline = null;
        if (this.flight && this.badge)
            this.badge.set_translation(0, 0, 0);
        this.flight = null;
    }

    _animate(motion, draw, finish) {
        const {duration, mode} = motion;
        const settings = St.Settings.get();
        if (!duration || !settings.enable_animations ||
            settings.reducedMotion === St.ReducedMotion.REDUCE) {
            finish();
            return null;
        }
        // The preview can change parents mid-flight. Its monitor's base stays
        // attached to the stage for the lifetime of the animation.
        const timeline = new Clutter.Timeline({actor: this.view.base, duration});
        timeline.set_progress_mode(mode);
        const tick = () => draw(timeline.get_progress());
        timeline.connect('new-frame', tick);
        timeline.connect('completed', finish);
        timeline.start();
        if (motion.curve) {
            // Clutter's first tick normally repeats the unchanged start frame.
            timeline.advance(8);
            tick();
        }
        return timeline;
    }

    _fly(actor, target, motion, done, trigger = null) {
        const entering = motion === Motion.enter;
        const dropping = motion === Motion.drop;
        const flying = entering || motion === Motion.park;
        // Preserve the unprojected frame and turn angle on rapid reversals.
        const previous = flying && this.flight;
        const start = previous?.base ?? this.frame;
        const phase = previous?.phase ?? (entering ? 0 : 1);
        const full = previous?.full ?? bounds(this.source);
        this._stop();
        const draw = t => {
            // The flight clock is linear so hover retargeting reuses the same
            // timestamp without applying Clutter easing to the spring twice.
            const progress = flying || dropping
                ? flightProgress(t * motion.duration, entering || dropping, trigger === 'card') : t;
            const base = interpolate(start, this.flight?.target ?? target, progress);
            if (flying) {
                this.flight.base = base;
                this.flight.phase = phase + ((entering ? 1 : 0) - phase) * progress;
                this.frame = flightFrame(base, full, this.flight.phase);
                this._moveBadge(this.flight.phase);
            } else {
                this.frame = base;
            }
            place(actor, this.frame);
        };
        if (flying)
            this.flight = {base: start, phase, full, target, draw};
        // Compress the timeline, but sample the entire original spring.
        const clock = flying && trigger === 'alt-tab'
            ? {...motion, duration: Math.round(motion.duration / 1.5)} : motion;
        this.timeline = this._animate(clock, draw, () => {
            this.timeline = null;
            this.frame = this.flight?.target ?? target;
            this.flight = null;
            if (flying && this.badge && !entering)
                this.badge.set_translation(0, 0, 0);
            done();
        });
        if (this.timeline)
            place(actor, this.frame);
    }

    park(target, motion, content, trigger = null) {
        this.following = false;
        if (!this.clone) {
            this.hovered = false;
            this.shade = new St.Widget({
                opacity: 0,
                style: 'border-radius: 16px; background-gradient-direction: horizontal;' +
                    'background-gradient-start: rgba(0,0,0,0.03); background-gradient-end: rgba(0,0,0,0.21);',
            });
            this.clone = makeClone(this.source, this.shade, content);
            this.layer.add_child(this.clone);
        }
        const visibleHeight = target.height;
        if (!target.tilt) {
            // The actor includes invisible client-side shadow margins. Align the
            // visible frames, preserving their original aspect ratios.
            const rect = this.source.meta_window.get_frame_rect();
            const scale = target.width / rect.width;
            target = {...target,
                x: target.x - (rect.x - this.source.x) * scale,
                y: target.y - (rect.y - this.source.y) * scale,
                width: this.source.width * scale, height: this.source.height * scale};
        }
        if (this.target && Object.keys(target).every(k => target[k] === this.target[k]))
            return;
        this.target = target;
        this.visibleHeight = visibleHeight;
        if (this.badge)
            this.badge.ease({y: this._badgeY(), ...Motion.rearrange});
        this.shade.ease({opacity: this.hovered || !target.tilt ? 0 : 255, ...motion,
            mode: motion === Motion.park || motion === Motion.drop ? Mode.EASE_OUT_EXPO : motion.mode});
        this.settle(motion, trigger);
    }

    syncVisibility() {
        // A parking flight can outlast the strip slide. Only unmap settled
        // clones, otherwise their source damage still wakes the compositor.
        if (this.clone?.get_parent() === this.layer)
            this.clone.visible = !this.view.collapsed || !!this.timeline;
    }

    _cardFrame() {
        if (this.pressed)
            return pressedFrame(this.target);
        return this.hovered && !this.waiting ? hoverFrame(this.target) : this.target;
    }

    settle(motion = Motion.rearrange, trigger = null) {
        const target = this._cardFrame();
        this._fly(this.clone, target, motion, () => this._settled(), trigger);
    }

    _settled() {
        place(this.clone, this.frame);
        if (this.clone.get_parent() === this.container) {
            this.container.remove_child(this.clone);
            this.layer.insert_child_below(this.clone, this.badge?.get_parent() ?? null);
        }
        this.syncVisibility();
    }

    _badgeY() {
        return Math.round((this.view.layout.height + this.visibleHeight) / 2 - this.badgeSize * 0.85);
    }

    attachBadge(row, size) {
        this.badge = row;
        this.badgeSize = size;
        row.y = this._badgeY();
        row.connect('destroy', () => {
            if (this.badge === row)
                this.badge = null;
        });
    }

    _moveBadge(phase) {
        if (!this.badge)
            return;
        const {x, y, width, height, horizon, tilt} = this.frame;
        const parent = this.badge.get_parent();
        // Track the projected lower edge as the icon moves towards its centre.
        const t = phase * 0.5;
        const bottom = y + height;
        const left = x + width * t - 8;
        const top = bottom + (horizon - bottom) * t * tilt / (1 + tilt) - this.badge.height * 0.85;
        // Hover enlarges the card, but the icon row has a fixed landing
        // position. Ease out the residual offset before the timeline ends.
        const weight = phase ** 2 / (phase ** 2 + (0.02 * (1 - phase)) ** 2);
        this.badge.set_translation((left - parent.x - this.badge.x) * weight,
            (top - parent.y - this.badge.y) * weight, 0);
    }

    setHovered(hovered) {
        if (!this.source || !this.clone || this.hovered === hovered)
            return;
        this.hovered = hovered;
        if (this.pull || this.pressed || this.waiting)
            return;
        this._retarget(hovered ? Motion.hoverIn : Motion.hoverOut);
    }

    setPressed(pressed, waiting = false) {
        if (!this.source || !this.clone || (!!this.pressed === pressed && !!this.waiting === waiting))
            return;
        // During parking, shrink the destination without restarting the flight.
        this.pressed = pressed;
        this.waiting = waiting;
        if (!this.pull)
            this._retarget(pressed ? Motion.press : Motion.release);
    }

    _retarget(motion) {
        // A hover can begin during parking and finish after landing. Animate
        // the destination without restarting the window's flight clock.
        const track = this.flight ? 'hoverTimeline' : 'timeline';
        const prior = (this.hoverTimeline ?? this.timeline)?.feedback;
        if (this.flight)
            this.hoverTimeline?.stop();
        else
            this._stop();
        this.shade.remove_transition('opacity');
        const start = this.flight?.target ?? this.frame;
        const target = this._cardFrame();
        const from = this.shade.opacity;
        const to = this.pressed || (this.hovered && !this.waiting) || !this.target.tilt ? 0 : 255;
        const light = to < from ? cardMotion.brighten : cardMotion.dim;
        const feedback = {target, to, curve: motion.curve, light, ms: 0};
        const update = (frame, opacity) => {
            this.shade.opacity = Math.round(opacity);
            if (this.flight) {
                this.flight.target = frame;
                this.flight.draw(this.timeline.get_progress());
            } else {
                this.frame = frame;
                place(this.clone, frame);
            }
        };
        const draw = t => {
            const ms = t * motion.duration;
            feedback.ms = ms;
            // Carry a short sweep's momentum through the reversal. Use only
            // the last target, so repeated crossings never queue animations.
            let base = start;
            let shade = from;
            if (prior) {
                const coast = Math.min(ms, 56, prior.ms);
                base = interpolate(start, prior.target, remaining(prior.curve, prior.ms, coast));
                const dt = prior.to === to ? ms : coast;
                shade += (prior.to - from) * remaining(prior.light, prior.ms, dt);
            }
            const opacity = prior?.to === to ? shade : shade + (to - shade) * light(ms);
            update(interpolate(base, target, motion.curve(ms)), opacity);
        };
        this[track] = this._animate(motion, draw, () => {
            this[track] = null;
            update(target, to);
            if (!this.flight)
                this._settled();
        });
        if (this[track])
            this[track].feedback = feedback;
    }

    _lift() {
        if (this.clone.get_parent() === this.layer) {
            this.layer.remove_child(this.clone);
            this.clone.show();
            this.container.add_child(this.clone);
        }
    }

    drag(x, y, {x: startX, y: startY, view, slot}) {
        if (!this.clone || !this.source)
            return;
        if (!this.pull) {
            const rect = this.source.meta_window.get_frame_rect();
            const buffer = this.source.meta_window.get_buffer_rect();
            const offset = pullOffset(rect);
            this.waiting = false;
            this.pull = {startX, startY, x, y, lift: 1, card: this.frame, shadow: this.clone.addDragShadow(),
                u: (rect.x - buffer.x + offset.x) / buffer.width,
                v: (rect.y - buffer.y + offset.y) / buffer.height};
            this._stop();
            this._lift();
            this.shade.ease({opacity: 0, ...Motion.shade});
            if (slot === null && !view.layout.flat) {
                const pull = this.pull;
                pull.lift = 0;
                this.timeline = this._animate(Motion.lift, t => {
                    pull.lift = liftProgress(t);
                    this._drawPull();
                }, () => {
                    this.timeline = null;
                    pull.lift = 1;
                    this._drawPull();
                });
            }
        }
        this.pull.x = x;
        this.pull.y = y;
        this._drawPull();
    }

    _drawPull() {
        const {x, y, card, lift} = this.pull;
        this.frame = pullFrame(bounds(this.source), card, x, y, this.pull, this.view.layout, lift);
        place(this.clone, this.frame);
    }

    _releasePull() {
        this._stop();
        const {shadow} = this.pull;
        this.pull = null;
        shadow.ease({opacity: 0, ...Motion.rearrange, onComplete: () => shadow.destroy()});
    }

    cancelPull() {
        this._releasePull();
        this.shade.ease({opacity: this.hovered || !this.target.tilt ? 0 : 255, ...Motion.shade});
        this.settle(Motion.drop);
    }

    hideSource() {
        // A Dock activation can paint the real window one frame before
        // the focus sync starts the flight. Save its original opacity once.
        this.originalOpacity ??= this.source.opacity;
        this.source.opacity = 0;
    }

    follow(frame) {
        this.following = true;
        if (!this.incoming) {
            this.incoming = makeClone(this.source);
            this.incoming.addDragShadow();
            this.container.add_child(this.incoming);
            this.hideSource();
        }
        this.frame = frame;
        place(this.incoming, frame);
    }

    enter(done, trigger = null) {
        // Fly above the outgoing group, independently of the strip sliding away.
        this.pressed = null;
        this.waiting = false;
        const motion = this.pull ? Motion.drop : Motion.enter;
        if (this.pull)
            this._releasePull();
        this._lift();
        this.incoming = this.clone;
        if (this.badge) {
            const button = this.badge.get_parent();
            this.badge.remove_transition('y');
            this.badge.set_position(button.x + this.badge.x, button.y + this.badge.y);
            button.remove_child(this.badge);
            this.container.add_child(this.badge);
            this.badge.ease({opacity: 0, ...Motion.badgeOut});
        }
        this.clone = null;
        this.shade.ease({opacity: 0, ...Motion.shade});
        this.shade = null;
        this.target = null;
        this.hideSource();
        this._fly(this.incoming, bounds(this.source), motion, done, trigger);
    }

    _clearIncoming() {
        if (this.incoming) {
            this.incoming.destroy();
            this.badge?.destroy();
            this.incoming = null;
        }
    }

    restoreSource() {
        if (this.originalOpacity !== undefined) {
            this.source.opacity = this.originalOpacity;
            this.originalOpacity = undefined;
        }
        this._clearIncoming();
    }

    destroy() {
        this._stop();
        if (this.source) {
            // Removing the last clone of a closing window may destroy its actor.
            this.source.disconnect(this._destroyId);
            this.restoreSource();
            this.clone?.destroy();
            this.source = null;
        }
    }
}
