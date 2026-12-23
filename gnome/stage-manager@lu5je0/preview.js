import Clutter from 'gi://Clutter';
import Graphene from 'gi://Graphene';
import St from 'gi://St';

import {flightFrame, hoverFrame, interpolate, projection} from './model.js';

const Mode = Clutter.AnimationMode;
export const Motion = {
    park: {duration: 460, mode: Mode.EASE_OUT_QUART},
    enter: {duration: 480, mode: Mode.EASE_OUT_QUART},
    rearrange: {duration: 220, mode: Mode.EASE_OUT_CUBIC},
    reveal: {duration: 240, mode: Mode.EASE_OUT_QUART},
    hide: {duration: 190, mode: Mode.EASE_IN_OUT_CUBIC},
    hover: {duration: 150, mode: Mode.EASE_OUT_QUART},
    shade: {duration: 120, mode: Mode.EASE_IN_OUT_SINE},
    badge: {duration: 190, delay: 90, mode: Mode.EASE_OUT_CUBIC},
    instant: {duration: 0, mode: Mode.EASE_OUT_CUBIC},
};

function place(actor, frame) {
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
    constructor({layer, container}, actor) {
        this.source = actor;
        this.layer = layer;
        this.container = container;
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
        if (this.flight && this.badge)
            this.badge.set_translation(0, 0, 0);
        this.flight = null;
    }

    _fly(actor, target, motion, done) {
        const {duration, mode} = motion;
        const entering = motion === Motion.enter;
        const flying = entering || motion === Motion.park;
        // Preserve the unprojected frame and turn angle on rapid reversals.
        const previous = flying && this.flight;
        const start = previous?.base ?? this.frame;
        const phase = previous?.phase ?? (entering ? 0 : 1);
        const full = previous?.full ?? bounds(this.source);
        this._stop();
        const finish = () => {
            this.timeline = null;
            this.flight = null;
            this.frame = target;
            if (flying && this.badge && !entering)
                this.badge.set_translation(0, 0, 0);
            done();
        };
        const settings = St.Settings.get();
        if (!duration || !settings.enable_animations ||
            settings.reducedMotion === St.ReducedMotion.REDUCE) {
            finish();
            return;
        }
        place(actor, this.frame);
        if (flying)
            this.flight = {base: start, phase, full};
        const timeline = new Clutter.Timeline({actor, duration});
        this.timeline = timeline;
        // get_progress() already applies the curve to elapsed time.
        timeline.set_progress_mode(mode);
        timeline.connect('new-frame', () => {
            const progress = timeline.get_progress();
            const base = interpolate(start, target, progress);
            if (flying) {
                this.flight.base = base;
                this.flight.phase = phase + ((entering ? 1 : 0) - phase) * progress;
                this.frame = flightFrame(base, full, this.flight.phase);
                this._moveBadge(this.flight.phase);
            } else {
                this.frame = base;
            }
            place(actor, this.frame);
        });
        timeline.connect('completed', finish);
        timeline.start();
    }

    park(target, motion) {
        this.following = false;
        if (!this.clone) {
            this._restoreSource();
            this.hovered = false;
            this.clone = new St.Widget({layout_manager: new Clutter.FixedLayout()});
            this.clone.add_child(new Clutter.Clone({source: this.source}));
            const frame = this.source.meta_window.get_frame_rect();
            this.shade = new St.Widget({
                x: frame.x - this.source.x, y: frame.y - this.source.y,
                width: frame.width, height: frame.height,
                opacity: 0,
                style: 'border-radius: 16px; background-gradient-direction: horizontal;' +
                    'background-gradient-start: rgba(0,0,0,0.04); background-gradient-end: rgba(0,0,0,0.32);',
            });
            this.clone.add_child(this.shade);
            this.clone.set_size(this.source.width, this.source.height);
            this.layer.add_child(this.clone);
        }
        if (this.clone.get_parent() === this.layer)
            this.layer.set_child_above_sibling(this.clone, null);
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
        this.shade.ease({opacity: this.hovered || !target.tilt ? 0 : 255, ...motion});
        this.settle(motion);
    }

    settle(motion = Motion.rearrange) {
        const hovered = this.hovered;
        const target = hovered ? hoverFrame(this.target) : this.target;
        this._fly(this.clone, target, motion, () => {
            place(this.clone, target);
            if (this.clone.get_parent() === this.container) {
                this.container.remove_child(this.clone);
                this.layer.insert_child_below(this.clone, this.badge?.get_parent() ?? null);
            }
            if (motion === Motion.park && this.hovered !== hovered)
                this.settle(Motion.hover);
        });
    }

    attachBadge(row) {
        this.badge = row;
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
        this.badge.set_translation(left - parent.x - this.badge.x, top - parent.y - this.badge.y, 0);
    }

    setHovered(hovered) {
        if (!this.source || !this.clone || this.hovered === hovered)
            return;
        this.hovered = hovered;
        this.shade.ease({opacity: hovered || !this.target.tilt ? 0 : 255, ...Motion.shade});
        if (!this.flight)
            this.settle(Motion.hover);
    }

    _lift() {
        if (this.clone.get_parent() === this.layer) {
            this.layer.remove_child(this.clone);
            this.container.add_child(this.clone);
        }
    }

    drag(dx, dy) {
        if (!this.clone || !this.source)
            return;
        this._stop();
        this._lift();
        const base = this.hovered ? hoverFrame(this.target) : this.target;
        this.frame = {...base, x: base.x + dx, y: base.y + dy, horizon: base.horizon + dy};
        place(this.clone, this.frame);
    }

    follow(frame) {
        this.following = true;
        if (!this.incoming) {
            this.incoming = new Clutter.Clone({source: this.source});
            this.incoming.set_size(this.source.width, this.source.height);
            this.container.add_child(this.incoming);
            this.originalOpacity = this.source.opacity;
            this.source.opacity = 0;
        }
        this.frame = frame;
        place(this.incoming, frame);
    }

    enter(done) {
        // Fly above the outgoing group, independently of the strip sliding away.
        this._lift();
        this.incoming = this.clone;
        if (this.badge) {
            const button = this.badge.get_parent();
            this.badge.set_position(button.x + this.badge.x, button.y + this.badge.y);
            button.remove_child(this.badge);
            this.container.add_child(this.badge);
            this.badge.ease({opacity: 0, ...Motion.hover});
        }
        this.clone = null;
        this.shade.ease({opacity: 0, ...Motion.shade});
        this.shade = null;
        this.target = null;
        this.originalOpacity = this.source.opacity;
        this.source.opacity = 0;
        this._fly(this.incoming, bounds(this.source), Motion.enter, done);
    }

    _clearIncoming() {
        if (this.incoming) {
            this.incoming.destroy();
            this.badge?.destroy();
            this.incoming = null;
        }
    }

    _restoreSource() {
        if (this.incoming) {
            this.source.opacity = this.originalOpacity;
            this._clearIncoming();
        }
    }

    destroy() {
        this._stop();
        if (this.source) {
            // Removing the last clone of a closing window may destroy its actor.
            this.source.disconnect(this._destroyId);
            this._restoreSource();
            this.clone?.destroy();
            this.source = null;
        }
    }
}
