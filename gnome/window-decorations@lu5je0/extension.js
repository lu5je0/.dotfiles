import Gio from 'gi://Gio';
import Meta from 'gi://Meta';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import {currentRules, getWindowIdentifiers, startRuleConfig, stopRuleConfig} from './config.js';
import {decoration, selectRule} from './rules.js';
import {createWindowEffect} from './effect.js';

const TYPES = [Meta.WindowType.NORMAL, Meta.WindowType.DIALOG, Meta.WindowType.MODAL_DIALOG];

export default class WindowDecorations extends Extension {
    enable() {
        this._windows = new Map();
        startRuleConfig(Gio.File.new_for_uri(import.meta.url).get_parent(), () => {
            for (const actor of this._windows.keys())
                this._refresh(actor);
        });
        this._mapId = global.window_manager.connect('map', (_wm, actor) => this._track(actor));
        // A background window can be minimized before Shell runs its map animation.
        this._createdId = global.display.connect('window-created', (_display, win) => {
            const actor = win.get_compositor_private();
            if (actor)
                this._track(actor);
        });
        for (const actor of global.get_window_actors())
            this._track(actor);
    }

    _track(actor) {
        const win = actor.meta_window;
        if (!win || this._windows.has(actor) || !TYPES.includes(win.get_window_type()))
            return;
        const signals = ['wm-class', 'gtk-application-id', 'window-type', 'maximized-horizontally',
            'maximized-vertically', 'fullscreen'].map(name =>
            win.connect('notify::' + name, () => this._refresh(actor)));
        const state = {win, signals, destroy: actor.connect('destroy', () => this._forget(actor))};
        signals.push(win.connect('notify::appears-focused', () => state.effect?.queue_repaint()));
        this._windows.set(actor, state);
        this._refresh(actor);
    }

    _refresh(actor) {
        const state = this._windows.get(actor);
        const {win} = state;
        const eligible = TYPES.includes(win.get_window_type()) && !win.customJS_ding?.desktopWindow &&
            win.get_gtk_application_id() !== 'com.desktop.ding' && !win.is_override_redirect();
        const config = currentRules();
        const style = eligible && decoration(selectRule(config, getWindowIdentifiers(win)),
            win.is_maximized(), win.is_fullscreen(), config.defaults);
        if (!style) {
            if (state.effect)
                actor.remove_effect(state.effect);
            state.effect = null;
            return;
        }
        if (!state.effect) {
            state.effect = createWindowEffect();
            state.effect.style = style;
            actor.add_effect_with_name('window-decorations', state.effect);
        } else {
            state.effect.style = style;
            state.effect.queue_repaint();
        }
        actor.queue_redraw();
    }

    _forget(actor) {
        const state = this._windows.get(actor);
        actor.disconnect(state.destroy);
        for (const id of state.signals)
            state.win.disconnect(id);
        if (state.effect)
            actor.remove_effect(state.effect);
        this._windows.delete(actor);
    }

    disable() {
        global.window_manager.disconnect(this._mapId);
        global.display.disconnect(this._createdId);
        stopRuleConfig();
        for (const actor of this._windows.keys())
            this._forget(actor);
        this._windows = null;
    }
}
