import Clutter from 'gi://Clutter';
import Cogl from 'gi://Cogl';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Meta from 'gi://Meta';
import Shell from 'gi://Shell';
import St from 'gi://St';

import * as AltTab from 'resource:///org/gnome/shell/ui/altTab.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import {Ornament} from 'resource:///org/gnome/shell/ui/popupMenu.js';
import * as QuickSettings from 'resource:///org/gnome/shell/ui/quickSettings.js';
import {MonitorGroup, WINDOW_ANIMATION_TIME} from 'resource:///org/gnome/shell/ui/workspaceAnimation.js';
import {Extension, InjectionManager} from 'resource:///org/gnome/shell/extensions/extension.js';
import {Stages, SwitchHistory, dragAnchor, dragFrame, pastStrip, pullOffset, shouldLift, strip, thumbnail} from './model.js';
import {bounds, Motion, Preview} from './preview.js';

// Zero actor opacity skips painting entirely. A transparent output lets
// Clutter allocate the card effects while the neighboring strip is idle.
const transparent = Cogl.Snippet.new(Cogl.SnippetHook.FRAGMENT, '', 'cogl_color_out = vec4(0.0);');

function appFor(window) {
    return Shell.WindowTracker.get_default().get_window_app(window);
}

function popupGrab() {
    return Main.actionMode === Shell.ActionMode.POPUP && global.stage.is_grabbed;
}

function matchesTrayProcess(window, pid, opening) {
    if (window.get_pid() === pid)
        return true;
    if (!opening)
        return false;
    // A tray app can start its settings in a separate process. Also check
    // the window class so a shared interpreter alone isn't a match.
    const exe = GLib.file_read_link(`/proc/${pid}/exe`);
    const name = GLib.path_get_basename(exe).toLowerCase();
    const id = window.get_wm_class()?.toLowerCase();
    return (id === name || id?.startsWith(name + '-')) &&
        exe === GLib.file_read_link(`/proc/${window.get_pid()}/exe`);
}

// wl-copy and wl-paste need keyboard focus on a temporary Wayland surface.
// Mutter can announce the window before the client supplies its app ID.
const WL_CLIPBOARD = 'io.github.bugaevc.wl-clipboard';

function isAppWindow(window) {
    return window.get_window_type() === Meta.WindowType.NORMAL &&
        window.get_wm_class() !== WL_CLIPBOARD;
}

function eligible(window) {
    // DING maps its desktop as a regular GTK window before assigning DESKTOP.
    if (window.customJS_ding?.desktopWindow ||
        (window.get_gtk_application_id() === 'com.desktop.ding' && window.title?.startsWith('@!')))
        return false;
    return isAppWindow(window) &&
        !window.skip_taskbar && !window.get_transient_for() &&
        !window.is_above() && window.can_minimize() &&
        (!window.is_on_all_workspaces() ||
            (Meta.prefs_get_workspaces_only_on_primary() && !window.is_on_primary_monitor()));
}

function monitorFor(x, y) {
    return Main.layoutManager.monitors.find(m => x >= m.x && x < m.x + m.width &&
        y >= m.y && y < m.y + m.height);
}

function coversMonitor(w, monitor) {
    if (w.is_fullscreen())
        return true;
    // Undecorated games can cover the display without requesting fullscreen.
    if (w.decorated || w.is_maximized())
        return false;
    const rect = w.get_frame_rect();
    return rect.x <= monitor.x && rect.y <= monitor.y &&
        rect.x + rect.width >= monitor.x + monitor.width &&
        rect.y + rect.height >= monitor.y + monitor.height;
}

function blocksStrip(w, layout) {
    return w.is_maximized() || w.get_frame_rect().x <= layout.x + layout.width / 5;
}

function focusedWindow() {
    let focus = global.display.focus_window;
    while (focus?.get_transient_for())
        focus = focus.get_transient_for();
    return focus;
}

function workspaceFor(monitor) {
    // On fixed secondary displays Mutter marks every window as sticky.
    return Meta.prefs_get_workspaces_only_on_primary() && monitor !== Main.layoutManager.primaryIndex
        ? null : global.workspace_manager.get_active_workspace();
}

// These periodic checks can occupy the Shell main thread for several frames.
// Match only the known GNOME 51 timers, never pressure events or redraws.
function isMaintenanceTimer(source) {
    const name = source?.get_name();
    if (name === '[gnome-shell] _runAllDeferredWork')
        return source.get_priority() === GLib.PRIORITY_DEFAULT;
    return (name === '[gjs] Garbage Collection' || name === '[gjs] Garbage Collection (Big Hammer)') &&
        source.get_priority() === GLib.PRIORITY_LOW;
}

export default class StageManager extends Extension {
    enable() {
        this._settings = this.getSettings();
        this._indicator = new QuickSettings.SystemIndicator();
        const toggle = new QuickSettings.QuickMenuToggle({
            title: '台前调度', icon_name: 'view-dual-symbolic', toggle_mode: true,
        });
        this._settings.bind('active', toggle, 'checked', Gio.SettingsBindFlags.DEFAULT);
        toggle.menu.setHeader('view-dual-symbolic', '台前调度');
        for (const [key, label] of [['show-recent', '显示最近使用的应用'], ['group-apps', '同一应用的窗口一起显示']]) {
            const item = toggle.menu.addAction(label, () =>
                this._settings.set_boolean(key, !this._settings.get_boolean(key)));
            const update = () => item.setOrnament(this._settings.get_boolean(key) ? Ornament.CHECK : Ornament.NONE);
            this._settings.connectObject('changed::' + key, update, toggle);
            update();
        }
        this._indicator.quickSettingsItems.push(toggle);
        Main.panel.statusArea.quickSettings.addExternalIndicator(this._indicator);
        this._settings.connectObject('changed::active', () => this._toggle(),
            'changed::show-recent', () => this._queue(),
            'changed::group-apps', () => {
                this._states?.clear();
                this._queue();
            }, this._indicator);
        this._toggle();
    }

    _toggle() {
        if (!this._settings.get_boolean('active')) {
            this._stop();
            return;
        }
        this._states = new Map();
        this._owned = new Set();
        this._watched = new Map();
        this._signals = [];
        this._views = new Map();
        this._workspaceLayers = new Set();
        this._maintenance = new Set();
        this._lastSource = 0;
        this._idleViews = new Map();
        this._workspaceChanged = false;
        this._scheduleNeighbors();
        this._watchSwitcher();
        this._revealAfterOverview = false;
        const queue = () => this._queue();
        const listen = (object, name, callback = queue) =>
            this._signals.push([object, object.connect(name, callback)]);
        listen(Main.layoutManager.uiGroup, 'destroy', () => this._stop());
        this._desktop = new St.Widget({layout_manager: new Clutter.FixedLayout()});
        global.window_group.add_child(this._desktop);
        listen(global.display, 'restacked', () => this._stackCards());
        this._history = new SwitchHistory();
        this._history.focus(focusedWindow());
        listen(global.display, 'notify::focus-window', () => {
            const focus = focusedWindow();
            if (focus?.get_wm_class() === WL_CLIPBOARD)
                return;
            this._trayAction = null;
            this._history.focus(focus);
            queue();
        });
        listen(global.display, 'window-demands-attention', (_display, w) => {
            if (this._trayAction && !this._trayAction.opening && w.minimized)
                this._activateTrayWindow(w, false);
        });
        listen(global.display, 'window-created', (_display, w) => {
            if (isAppWindow(w)) {
                this._watch(w, true);
                this._dockAction?.windows.add(w);
                if (this._trayAction && !this._trayAction.opening && popupGrab()) {
                    this._trayAction.opening = true;
                    this._watched.get(w).trayAction = this._trayAction;
                } else {
                    this._trayAction = null;
                }
            }
            this._queue();
        });
        listen(global.stage, 'notify::is-grabbed', () => {
            if (!global.stage.is_grabbed && this._waitingForFocus)
                queue();
        });
        listen(global.display, 'workareas-changed');
        listen(global.display, 'in-fullscreen-changed');
        listen(global.display, 'grab-op-begin', (_d, w, op) => {
            if (op !== Meta.GrabOp.MOVING || !eligible(w))
                return;
            const view = this._views.get(w.get_monitor());
            if (!view?.model.canSeparate(w))
                return;
            this._endMove();
            if (view.expanded) {
                view.expanded = null;
                this._render(view);
            }
            this._moving = {window: w, view, rect: w.get_frame_rect(), initial: w.get_buffer_rect(),
                update: global.stage.connect('before-update', () => this._followWindow())};
        });
        listen(global.window_manager, 'show-tile-preview', (_wm, w, rect, monitor) => {
            const move = this._moving;
            if (move?.window !== w || move.view.monitor.index !== monitor ||
                rect.x !== move.view.area.x || rect.width >= move.view.area.width)
                return;
            // Suppress only the left preview, leaving top/right snapping untouched.
            Main.wm._tilePreview?.close();
            Main.wm._tilePreview?.hide();
        });
        listen(global.display, 'grab-op-end', (_d, w) => this._dropWindow(w));
        listen(global.window_manager, 'map');
        listen(Main.uiGroup, 'child-added', (_parent, actor) => {
            if (!(actor instanceof MonitorGroup))
                return;
            if (actor.index === Main.layoutManager.primaryIndex)
                this._protectWorkspaceSwitch();
            if (this._settings.get_boolean('show-recent')) {
                for (const group of actor._workspaceGroups)
                    this._workspaceCards(group, actor._monitor);
            }
        });
        listen(global.workspace_manager, 'active-workspace-changed', () => {
            this._trayAction = null;
            this._dockAction = null;
            this._workspaceChanged = true;
            this._scheduleNeighbors();
            this._queue(true);
        });
        listen(global.workspace_manager, 'workspace-removed');
        listen(Main.layoutManager, 'monitors-changed', () => {
            this._clearViews();
            this._states.clear();
            queue();
        });
        listen(Main.overview, 'showing', () => this._clearViews());
        listen(Main.overview, 'hiding', () => this._prepareOverviewExit());
        listen(Main.overview, 'hidden', () => {
            this._revealAfterOverview = true;
            this._scheduleNeighbors();
            this._queue();
        });
        listen(Main.sessionMode, 'updated');
        listen(global.stage, 'captured-event', (_stage, event) => this._event(event));
        this._queue();
    }

    // The app association can settle after window-created. Remember only
    // new windows and the stages that were visible at the middle click.
    expectDockWindow(app) {
        if (!this._signals)
            return null;
        const groups = [...this._views.values()].map(view => view.model.active).filter(Boolean);
        const action = {id: app.get_id(), groups: new WeakSet(groups), windows: new WeakSet(),
            until: GLib.get_monotonic_time() + 5000000};
        this._dockAction = action;
        return () => {
            if (this._dockAction === action)
                this._dockAction = null;
        };
    }

    _takeDockWindow(windows, model) {
        const action = this._dockAction;
        if (!action)
            return null;
        if (GLib.get_monotonic_time() > action.until) {
            this._dockAction = null;
            return null;
        }
        const match = windows.find(w => action.windows.has(w) && appFor(w)?.get_id() === action.id);
        if (!match)
            return null;
        this._dockAction = null;
        return !match.minimized && action.groups.has(model.active) ? match : null;
    }

    // A parked Wayland window may only request attention after a tray click.
    // Resolve the item's unique bus name only when there is a window to match.
    expectTrayActivation(bus) {
        if (!this._signals)
            return null;
        const action = {bus, time: global.get_current_time(), until: GLib.get_monotonic_time() + 1500000};
        this._trayAction = action;
        return () => {
            if (this._trayAction === action)
                this._trayAction = null;
        };
    }

    async _activateTrayWindow(w, opening) {
        const action = this._trayAction;
        if (GLib.get_monotonic_time() > action.until)
            return;
        let pid;
        try {
            const reply = await Gio.DBus.session.call('org.freedesktop.DBus',
                '/org/freedesktop/DBus', 'org.freedesktop.DBus', 'GetConnectionUnixProcessID',
                new GLib.Variant('(s)', [action.bus]), new GLib.VariantType('(u)'),
                Gio.DBusCallFlags.NONE, 500, null);
            [pid] = reply.deepUnpack();
            if (this._trayAction !== action || !!action.opening !== opening ||
                GLib.get_monotonic_time() > action.until || !this._watched.has(w) ||
                !eligible(w) || !w.located_on_workspace(global.workspace_manager.get_active_workspace()) ||
                !matchesTrayProcess(w, pid, opening))
                return;
        } catch {
            return; // Either process may have exited.
        }
        if (opening) {
            this._trayAction = null;
            if (popupGrab() && !w.minimized)
                w.activate(action.time);
            return;
        }
        if (!w.minimized || ![Shell.ActionMode.NORMAL, Shell.ActionMode.POPUP].includes(Main.actionMode))
            return;
        const model = this._views.get(w.get_monitor())?.model;
        if (!model?.recent.some(group => group.includes(w)))
            return;
        this._trayAction = null;
        // The tray identifies a process, not a specific document or chat.
        for (const other of this._watched.keys()) {
            if (other !== w && other.get_pid() === pid && eligible(other))
                return;
        }
        w.activate(action.time);
    }

    _orderSwitcher(list, binding) {
        if (!this._owned.size)
            return;
        // Quick app switches activate the first window of the second app.
        // Keep the focused app first, but don't bounce back to a floating PiP.
        const focus = focusedWindow();
        const deferPinned = /^switch-applications(-backward)?$/.test(binding)
            ? w => w !== focus && w.is_above() : null;
        const compare = (a, b) => this._history.compare(a, b, this._owned, deferPinned);
        // Keep Shell's filtering and app grouping. The popup indexes its
        // icons, clickable buttons and thumbnail arrows in the same order.
        const rows = list.icons.map((icon, i) => {
            icon.cachedWindows?.sort(compare);
            return {icon, button: list._items[i], arrow: list._arrows?.[i],
                window: icon.cachedWindows?.[0] ?? icon.window};
        });
        rows.sort((a, b) => compare(a.window, b.window));
        rows.forEach(({icon, button, arrow, window}, i) => {
            list.icons[i] = icon;
            list._items[i] = button;
            if (list._arrows)
                list._arrows[i] = arrow;
            if (list.windows)
                list.windows[i] = window;
            if (list._list.get_child_at_index(i) !== button)
                list._list.set_child_at_index(button, i);
        });
    }

    _watchSwitcher() {
        // The same popup handles Super+Tab and Alt+`. Only a committed Alt+Tab
        // selection should affect the next pair of flights, including quick taps.
        const manager = this;
        const altTab = new WeakSet();
        this._switcher = new InjectionManager();
        for (const popup of [AltTab.AppSwitcherPopup, AltTab.WindowSwitcherPopup]) {
            this._switcher.overrideMethod(popup.prototype, '_initialSelection', original =>
                function (backward, binding) {
                    manager._orderSwitcher(this._switcherList, binding);
                    if (this._modifierMask === Clutter.ModifierType.MOD1_MASK &&
                        /^switch-(applications|windows)(-backward)?$/.test(binding))
                        altTab.add(this);
                    return original.call(this, backward, binding);
                });
            this._switcher.overrideMethod(popup.prototype, '_finish', original =>
                function (...args) {
                    if (altTab.has(this)) {
                        const item = this._items[this._selectedIndex];
                        manager._altTabTarget = item?.cachedWindows?.[Math.max(0, this._currentWindow)] ??
                            item?.window;
                        manager._queue();
                    }
                    return original.apply(this, args);
                });
        }
    }

    _watch(w, created = false) {
        if (this._watched.has(w))
            return;
        const ids = ['notify::fullscreen', 'notify::above', 'notify::on-all-workspaces', 'notify::wm-class',
            'notify::window-type', 'notify::skip-taskbar',
            'workspace-changed', 'position-changed', 'size-changed'].map(signal =>
            w.connect(signal, () => this._queue()));
        const state = {ids, created};
        ids.push(w.connect('notify::minimized', () => {
            const view = this._views.get(w.get_monitor());
            if (!w.minimized)
                this._owned.delete(w);
            state.parking = w.minimized && !this._owned.has(w) &&
                view?.model.active?.includes(w);
            // Dock activation unminimizes before focus changes. Stop Shell
            // from moving the source to the dock before the card reads it.
            const restoring = !w.minimized && !view?.model.active?.includes(w) && view?.previews.get(w);
            const actor = w.get_compositor_private();
            if (actor && (state.parking || restoring?.clone))
                Main.wm.skipNextEffect(actor);
            if (restoring?.clone)
                restoring.hideSource();
            this._queue(state.parking);
        }));
        ids.push(w.connect('unmanaged', () => {
            if (this._moving?.window === w)
                this._endMove();
            this._owned.delete(w);
            this._unwatch(w);
            this._queue();
        }));
        this._watched.set(w, state);
        // Parking before the first buffer is drawn can leave an empty clone.
        const actor = created && w.get_compositor_private();
        if (actor) {
            state.firstFrame = actor.connect('first-frame', () => {
                actor.disconnect(state.firstFrame);
                state.firstFrame = 0;
                this._queue();
            });
        }
    }

    _unwatch(w) {
        const {ids, firstFrame} = this._watched.get(w);
        if (firstFrame)
            w.get_compositor_private()?.disconnect(firstFrame);
        for (const id of ids)
            w.disconnect(id);
        this._watched.delete(w);
    }

    _queue(beforePaint = false) {
        if (!this._signals || this._beforePaint)
            return;
        // Mutter hides a manually minimized actor before the next idle.
        // Coalesce the whole batch (including Show Desktop) before paint.
        if (beforePaint) {
            if (this._idle)
                GLib.source_remove(this._idle);
            this._idle = 0;
            this._beforePaint = global.compositor.get_laters().add(Meta.LaterType.BEFORE_REDRAW, () => {
                this._beforePaint = 0;
                this._sync();
                return GLib.SOURCE_REMOVE;
            });
            return;
        }
        if (this._idle)
            return;
        this._idle = GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, () => {
            this._idle = 0;
            this._sync();
            return GLib.SOURCE_REMOVE;
        });
    }

    _prepareOverviewExit() {
        // Shell has activated the selection but hasn't animated the workspace
        // yet. Its exit layout uses the minimized state of every window.
        const focus = focusedWindow();
        if (!focus || focus.minimized || Main.sessionMode.isLocked)
            return;
        const monitor = focus.get_monitor();
        const ws = workspaceFor(monitor);
        const model = this._states.get(ws)?.get(monitor);
        const selected = model?.groupOf(focus);
        if (!selected || selected === model.active)
            return;
        const present = w => this._watched.has(w) && w.get_monitor() === monitor &&
            (!ws || w.located_on_workspace(ws)) && eligible(w);
        if (!present(focus))
            return;
        const previous = model.active;
        model.select(selected, focus);
        for (const w of previous ?? []) {
            if (!present(w) || w.minimized)
                continue;
            const actor = w.get_compositor_private();
            if (actor) {
                this._retainFrame(w, actor);
                this._minimize(w, actor);
            }
        }
        for (const w of selected.slice().reverse()) {
            if (present(w)) {
                this._restore(w, true);
                w.raise();
            }
        }
    }

    _deferFullscreenSwitch(view, list, focus) {
        const {active} = view.model;
        const switching = focus && !focus.minimized && list.includes(focus) &&
            active && !active.includes(focus) &&
            active.some(w => list.includes(w) && !w.minimized && coversMonitor(w, view.monitor));
        if (view.pendingFocus && (!switching || view.pendingFocus !== focus)) {
            if (view.focusTimer)
                GLib.source_remove(view.focusTimer);
            view.focusTimer = 0;
            view.pendingFocus = null;
        }
        if (!switching)
            return false;
        // A helper can briefly take focus while a game is presenting. Require
        // stable focus before minimizing the game, without refocusing it or
        // undoing an explicit minimize. Overview selections use their own path.
        if (!view.pendingFocus) {
            view.pendingFocus = focus;
            view.focusTimer = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 220, () => {
                view.focusTimer = 0;
                this._queue();
                return GLib.SOURCE_REMOVE;
            });
        }
        if (view.focusTimer)
            return true;
        view.pendingFocus = null;
        return false;
    }

    _sync() {
        const altTabTarget = this._altTabTarget;
        this._altTabTarget = null;
        if (Main.overview.visible || Main.sessionMode.isLocked || !Main.sessionMode.hasWindows) {
            this._workspaceChanged = false;
            this._clearViews();
            return;
        }
        // Desktop Icons can assign DESKTOP after the initial restack.
        this._stackCards();
        const manager = global.workspace_manager;
        const ws = manager.get_active_workspace();
        for (const old of this._states.keys()) {
            if (old && (old.index() < 0 || manager.get_workspace_by_index(old.index()) !== old))
                this._states.delete(old);
        }
        const focus = focusedWindow();
        const popup = popupGrab();
        this._waitingForFocus = false;
        const windows = global.display.get_tab_list(Meta.TabList.NORMAL_ALL, ws).filter(w => {
            if (w.get_window_type() === Meta.WindowType.NORMAL)
                this._watch(w);
            const state = this._watched.get(w);
            if (!eligible(w)) {
                if (state)
                    state.pinned = w.is_above();
                this._restore(w);
                return false;
            }
            const actor = w.get_compositor_private();
            if (state.firstFrame || !actor || actor.width <= 0 || actor.height <= 0)
                return false;
            // Wait for the first buffer before activating a tray window.
            // Earlier, Mutter may not have added it to the stack yet.
            if (state.trayAction) {
                if (state.trayAction === this._trayAction && popup && w !== focus && !w.minimized)
                    this._activateTrayWindow(w, true);
                state.trayAction = null;
            }
            // Mutter queues focus until the last popup releases its grab.
            // Minimizing the new window now would cancel that focus request.
            if (state.created && popup && w !== focus && !w.minimized) {
                this._waitingForFocus = true;
                return false;
            }
            state.created = false;
            return true;
        });
        for (const m of Main.layoutManager.monitors) {
            const workspace = workspaceFor(m.index);
            if (!this._states.has(workspace))
                this._states.set(workspace, new Map());
            const states = this._states.get(workspace);
            const list = windows.filter(w => w.get_monitor() === m.index);
            if (!states.has(m.index))
                states.set(m.index, new Stages());
            const model = states.get(m.index);
            if (this._views.get(m.index)?.model !== model)
                this._removeView(m.index, this._workspaceChanged);
            if (!list.length) {
                states.delete(m.index);
                this._removeView(m.index);
                continue;
            }
            if (this._idleViews.has(model)) {
                const idle = this._idleViews.get(model);
                this._idleViews.delete(model);
                if (this._matches(idle, list)) {
                    idle.warmup?.destroy();
                    Shell.util_set_hidden_from_pick(idle.base, false);
                    idle.base.opacity = 255;
                    this._views.set(m.index, idle);
                } else {
                    this._destroyView(idle);
                }
            }
            const view = this._views.get(m.index) ?? this._newView(m, model, workspace);
            if (this._deferFullscreenSwitch(view, list, focus)) {
                if (focus === altTabTarget)
                    this._altTabTarget = focus;
                continue;
            }
            // Only unmanaged windows leave _watched. Moving a window to
            // another workspace doesn't count as closing it.
            const closed = model.active?.every(w => !this._watched.has(w));
            const parking = [];
            for (const w of list) {
                const state = this._watched.get(w);
                if (state.pinned) {
                    state.pinned = false;
                    model.unpin(w);
                }
                if (state.parking)
                    parking.push(w);
            }
            model.sync(list, focus?.minimized ? null : focus,
                w => appFor(w)?.get_id() ?? w.get_wm_class(), this._settings.get_boolean('group-apps'),
                this._takeDockWindow(list, model));
            if (parking.length)
                model.parkMinimized(parking);
            if (this._moving?.view === view && !model.canSeparate(this._moving.window))
                this._endMove();
            const next = closed && !model.active
                ? this._history.previousStage(model.groups, this._owned) : null;
            if (next)
                model.select(next);
            if (closed || parking.length)
                view.offset = 0;
            this._render(view, altTabTarget && focus === altTabTarget && list.includes(focus) ? 'alt-tab' : null);
            for (const w of parking)
                this._watched.get(w).parking = false;
            if (next && (!focus || focus.get_window_type() === Meta.WindowType.DESKTOP ||
                focus.get_monitor() === m.index))
                next[0].activate(global.get_current_time());
        }
        this._revealAfterOverview = false;
        this._workspaceChanged = false;
        for (const [model, view] of this._idleViews) {
            const {workspace, monitor} = view;
            if (this._states.get(workspace)?.get(monitor.index) !== model ||
                (!view.sliding && Math.abs(workspace.index() - ws.index()) !== 1) ||
                !this._settings.get_boolean('show-recent') ||
                model.groups.some(g => g.some(w => !this._watched.has(w) || !w.located_on_workspace(workspace)))) {
                this._idleViews.delete(model);
                this._destroyView(view);
            }
        }
    }

    _protectWorkspaceSwitch() {
        if (this._timerLookup)
            return;
        const context = GLib.MainContext.default();
        const start = GLib.get_monotonic_time();
        const end = start + (WINDOW_ANIMATION_TIME + 32) * 1000;
        const check = id => {
            const source = context.find_source_by_id(id);
            if (!isMaintenanceTimer(source)) {
                this._maintenance.delete(id);
                return;
            }
            const due = source.get_ready_time();
            if (due >= end) {
                this._maintenance.add(id);
                return;
            }
            // Drop the ID after a single adjustment, even on rapid reversals.
            this._maintenance.delete(id);
            if (due >= start)
                source.set_ready_time(end);
        };
        // GLib exposes lookup by ID only. Inspect new IDs in bounded idle
        // batches, never on the animation clock or synchronously at startup.
        let cursor;
        const last = this._timerLookup = GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, () => {
            if (Main.wm._workspaceAnimation._switchData && GLib.get_monotonic_time() < end) {
                if (cursor === undefined) {
                    this._maintenance.forEach(check);
                    cursor = last - 1;
                }
                const floor = Math.max(this._lastSource, last - 4096);
                const limit = Math.max(floor, cursor - 256);
                while (cursor > limit)
                    check(cursor--);
                if (cursor > floor)
                    return GLib.SOURCE_CONTINUE;
            }
            this._lastSource = last;
            this._timerLookup = 0;
            return GLib.SOURCE_REMOVE;
        });
    }

    _scheduleNeighbors() {
        if (this._neighbors)
            GLib.source_remove(this._neighbors);
        this._neighbors = GLib.timeout_add(GLib.PRIORITY_LOW, 360, () => {
            this._neighbors = 0;
            if (!this._settings.get_boolean('show-recent') || Main.overview.visible ||
                Main.sessionMode.isLocked || !Main.sessionMode.hasWindows || Main.wm._workspaceAnimation._switchData)
                return GLib.SOURCE_REMOVE;
            const manager = global.workspace_manager;
            const active = manager.get_active_workspace_index();
            for (const index of [active - 1, active + 1]) {
                if (index >= 0 && index < manager.n_workspaces)
                    this._prepareNeighbor(manager.get_workspace_by_index(index));
            }
            return GLib.SOURCE_REMOVE;
        });
    }

    // Prepare only already parked windows. Never change another desktop's
    // focus, stacking, minimized state or fullscreen policy in the background.
    _prepareNeighbor(ws) {
        const list = global.display.get_tab_list(Meta.TabList.NORMAL_ALL, ws);
        for (const m of Main.layoutManager.monitors) {
            if (!workspaceFor(m.index) || m.inFullscreen)
                continue;
            const saved = this._states.get(ws)?.get(m.index);
            if (this._idleViews.has(saved))
                continue;
            const windows = list.filter(w => w.get_monitor() === m.index && eligible(w));
            if (!windows.some(w => w.minimized) || windows.some(w => !w.get_compositor_private()?.width))
                continue;
            const model = saved ?? new Stages();
            if (!saved)
                model.sync(windows, null, w => appFor(w)?.get_id() ?? w.get_wm_class(),
                    this._settings.get_boolean('group-apps'));
            const layout = strip(Main.layoutManager.getWorkAreaForMonitor(m.index), model.recent.length);
            if (!this._matches({model, monitor: m, layout}, windows))
                continue;
            if (!this._states.has(ws))
                this._states.set(ws, new Map());
            this._states.get(ws).set(m.index, model);
            for (const w of windows)
                this._watch(w);
            const view = this._newView(m, model, ws, true);
            this._render(view);
            const clone = new Clutter.Clone({source: view.layer});
            clone.add_effect(Clutter.ShaderEffect.new_with_snippet(transparent));
            Shell.util_set_hidden_from_pick(clone, true);
            Main.uiGroup.insert_child_below(clone, global.window_group);
            view.warmup = clone;
            let timeout = GLib.timeout_add(GLib.PRIORITY_LOW, 130, () => {
                timeout = 0;
                clone.destroy();
                return GLib.SOURCE_REMOVE;
            });
            clone.connect('destroy', () => {
                if (timeout)
                    GLib.source_remove(timeout);
                view.warmup = null;
            });
        }
    }

    // Avoid rebuilding full-resolution shader surfaces on the first frame.
    // A live clone also follows hover feedback during a cancelled swipe.
    _workspaceCards(group, monitor) {
        const ws = group.workspace;
        const windows = global.display.get_tab_list(Meta.TabList.NORMAL_ALL, ws)
            .filter(w => w.get_monitor() === monitor.index && eligible(w));
        const parked = windows.filter(w => w.minimized && w.get_compositor_private());
        if (!parked.length)
            return;

        const saved = this._states.get(ws)?.get(monitor.index);
        const current = this._views.get(monitor.index);
        const cached = current && current.model === saved ? current : this._idleViews.get(saved);
        if (cached && this._canSuspend(cached) && this._matches(cached, windows)) {
            const layer = new Clutter.Clone({name: 'stage-workspace-cards', source: cached.layer,
                x: -monitor.x, y: -monitor.y});
            group._background.add_child(layer);
            this._workspaceLayers.add(layer);
            // A shortcut may wrap from the last desktop to the first. Keep
            // the departing source alive until Shell releases its clone.
            cached.sliding = layer;
            layer.connect('destroy', () => {
                this._workspaceLayers.delete(layer);
                if (cached.sliding !== layer)
                    return;
                cached.sliding = null;
                if (this._idleViews.has(saved) &&
                    Math.abs(ws.index() - global.workspace_manager.get_active_workspace_index()) > 1)
                    this._queue();
            });
            return;
        }
        const model = new Stages();
        // sync() prunes groups in place. Keep the actual workspace state intact
        // when a window has moved or closed while the workspace was inactive.
        model.groups = saved?.groups.map(g => g.slice()) ?? [];
        model.sync(parked, null, w => appFor(w)?.get_id() ?? w.get_wm_class(),
            this._settings.get_boolean('group-apps'));
        const groups = model.groups;
        const layout = strip(Main.layoutManager.getWorkAreaForMonitor(monitor.index), groups.length);
        if (windows.some(w => !w.minimized && (coversMonitor(w, monitor) || blocksStrip(w, layout))))
            return;

        const layer = new St.Widget({name: 'stage-workspace-cards', x: -monitor.x, y: -monitor.y,
            layout_manager: new Clutter.FixedLayout()});
        Shell.util_set_hidden_from_pick(layer, true);
        group._background.add_child(layer);
        const view = {layer, layout, previews: new Map(), passive: true};
        this._workspaceLayers.add(layer);
        layer.connect('destroy', () => {
            this._workspaceLayers.delete(layer);
            for (const preview of view.previews.values())
                preview.destroy();
        });
        const offset = current && current.model === saved ? Math.min(current.offset, groups.length - layout.slots) : 0;
        const shown = groups.slice(offset, offset + layout.slots);
        for (const [i, stack] of shown.entries()) {
            for (let depth = stack.length - 1; depth >= 0; depth--) {
                const w = stack[depth];
                const actor = w.get_compositor_private();
                const preview = new Preview(view, actor);
                view.previews.set(w, preview);
                preview.park(thumbnail(layout, i, depth, actor), Motion.instant, this._watched.get(w)?.steamFrame);
            }
        }
        shown.forEach((stack, i) => this._button(view, stack, i, 0));
    }

    _stackCards() {
        // Mutter can lower all windows below custom actors when it restacks.
        // Keep both card content and input above desktop icons but below apps.
        const group = global.window_group;
        const desktop = group.get_children().findLast(actor =>
            actor.meta_window?.get_window_type() === Meta.WindowType.DESKTOP) ??
            Main.layoutManager._backgroundGroup;
        if (this._desktop.get_previous_sibling() !== desktop)
            group.set_child_above_sibling(this._desktop, desktop);
    }

    _newView(monitor, model, workspace, idle = false) {
        const base = new St.Widget({layout_manager: new Clutter.FixedLayout()});
        const container = new St.Widget({layout_manager: new Clutter.FixedLayout()});
        for (const actor of [base, container])
            actor.set_clip(monitor.x, monitor.y, monitor.width, monitor.height);
        this._desktop.add_child(base);
        Main.layoutManager.addChrome(container);
        const layer = new St.Widget({layout_manager: new Clutter.FixedLayout()});
        base.add_child(layer);
        const edge = new St.Widget({reactive: true, width: 1, visible: false});
        Main.layoutManager.addChrome(edge);
        const view = {monitor, model, workspace, base, container, layer, edge, previews: new Map(), buttons: [], offset: 0};
        const cancelReveal = () => {
            if (view.dwell)
                GLib.source_remove(view.dwell);
            view.dwell = 0;
        };
        edge.connect('leave-event', () => {
            cancelReveal();
            return Clutter.EVENT_PROPAGATE;
        });
        edge.connect('destroy', cancelReveal);
        edge.connect('enter-event', () => {
            cancelReveal();
            view.dwell = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 240, () => {
                view.dwell = 0;
                if (!edge.visible || global.get_pointer()[0] !== monitor.x || view.fullscreen ||
                    Main.actionMode !== Shell.ActionMode.NORMAL || this._moving || view.watch)
                    return GLib.SOURCE_REMOVE;
                // Client windows can consume motion events. Check the pointer only
                // while the strip is temporarily open, including gaps between cards.
                view.watch = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 32, () => {
                    const [x, y] = global.get_pointer();
                    const {layout, area} = view;
                    if (this._drag?.view === view || (x >= monitor.x && x < layout.x + layout.width &&
                        y >= area.y && y < area.y + area.height))
                        return GLib.SOURCE_CONTINUE;
                    view.watch = 0;
                    view.expanded = null;
                    this._render(view);
                    return GLib.SOURCE_REMOVE;
                });
                this._render(view);
                return GLib.SOURCE_REMOVE;
            });
            return Clutter.EVENT_PROPAGATE;
        });
        if (idle)
            this._suspend(view);
        else
            this._views.set(monitor.index, view);
        return view;
    }

    _visibility(view) {
        const {model, layer, layout, monitor, edge, area, autoHide} = view;
        const right = layout.x + layout.width;
        if (view.watch && (view.fullscreen || !autoHide || view.active !== model.active)) {
            GLib.source_remove(view.watch);
            view.watch = 0;
        }
        view.active = model.active;
        const hidden = autoHide && !view.watch;
        edge.set_position(monitor.x, area.y);
        edge.height = area.height;
        edge.visible = hidden && !view.fullscreen;
        // Include any left-hand dock inset and the hover enlargement.
        const offscreen = monitor.x - right - 12;
        const x = hidden ? offscreen : 0;
        // Only an explicit edge reveal may float over an app. Keep that
        // layer raised until its slide-out finishes.
        const parent = view.watch ? view.container : view.base;
        if (!hidden && layer.get_parent() !== parent) {
            layer.get_parent().remove_child(layer);
            parent.insert_child_at_index(layer, 0);
        }
        // Reparenting can cancel the edge animation while its target is
        // unchanged. Resume the remaining distance on the desktop layer.
        const resuming = view.shift === x;
        if (resuming && (layer.translation_x === x || layer.get_transition('translation-x')))
            return;
        const initial = view.shift === undefined;
        const reveal = initial && this._revealAfterOverview && !hidden && view.cardCount > 0;
        if (reveal)
            layer.translation_x = offscreen;
        view.shift = x;
        if (!hidden && view.collapsed) {
            view.collapsed = false;
            for (const preview of view.previews.values())
                preview.syncVisibility();
        }
        let motion;
        if (initial && !reveal)
            motion = Motion.instant;
        else if (hidden)
            motion = layer.get_parent() === view.container ? Motion.edgeHide : Motion.hide;
        else if (view.watch)
            motion = Motion.edgeReveal;
        else
            motion = reveal || resuming || this._moving ? Motion.reveal : Motion.uncover;
        layer.ease({translation_x: x, ...motion, onComplete: () => {
            if (!hidden || view.watch || view.shift !== x)
                return;
            view.collapsed = true;
            for (const preview of view.previews.values())
                preview.syncVisibility();
            if (layer.get_parent() === view.container) {
                view.container.remove_child(layer);
                view.base.add_child(layer);
            }
        }});
    }

    _render(view, trigger = null) {
        const {monitor, model, previews, layer} = view;
        const fullscreen = model.active?.some(w => coversMonitor(w, monitor));
        view.fullscreen = fullscreen || monitor.inFullscreen;
        const area = fullscreen ? monitor : Main.layoutManager.getWorkAreaForMonitor(monitor.index);
        view.area = area;
        const recent = model.recent;
        if (view.expanded && (!recent.includes(view.expanded) || view.expanded.length < 2 ||
            view.active !== model.active))
            view.expanded = null;
        // Spreading a stack changes its presentation only. Keep group membership
        // intact until a window is actually dragged out.
        const groups = view.expanded
            ? recent.flatMap(group => group === view.expanded ? group.map(w => [w]) : [group])
            : recent;
        view.cardCount = groups.length;
        // Decide whether the permanent strip fits before widening the temporary one.
        const dropping = this._moving?.view === view && this._moving.reserve;
        const stack = dropping && model.returnStack(this._moving.window);
        const reserve = dropping && !stack ? 1 : 0;
        const regular = strip(area, groups.length + reserve);
        if (stack)
            view.offset = Math.max(0, groups.indexOf(stack) - regular.slots + 1);
        view.autoHide = !dropping && groups.length > 0 && (view.fullscreen ||
            !this._settings.get_boolean('show-recent') || model.active?.some(w => blocksStrip(w, regular)));
        // Slide the original cards away without widening them underneath the window.
        const flat = view.autoHide && (view.watch || view.layout?.flat);
        const revealingFlat = flat && view.watch && view.collapsed;
        const layout = flat ? strip(area, groups.length, true) : regular;
        if (flat && !view.layout?.flat && view.shift < 0)
            layer.translation_x = monitor.x - layout.x - layout.width - 12;
        view.layout = layout;
        // Reparent the strip before starting timelines on its children.
        this._visibility(view);
        const slots = layout.slots - reserve;
        view.offset = Math.min(view.offset, groups.length - slots);
        const shown = groups.slice(view.offset, view.offset + slots);
        const visible = new Set(shown.flat());
        for (const [w, preview] of previews) {
            if (!preview.source || (!visible.has(w) && !model.active?.includes(w))) {
                preview.destroy();
                previews.delete(w);
            }
        }
        // Dock activation already unminimized the focused window. Raise it
        // last as part of the group, even though only its siblings need restoring.
        const preparing = this._idleViews.has(model);
        const active = preparing ? [] : model.active ?? [];
        const restoring = active.some(w => w.minimized);
        for (let i = active.length - 1; i >= 0; i--) {
            const w = active[i];
            const preview = previews.get(w);
            const state = this._watched.get(w);
            if (state?.steamFrame && !preview)
                state.steamFrame = null;
            if (w.minimized)
                this._restore(w, true);
            if (restoring)
                w.raise();
            if (preview?.clone) {
                preview.enter(() => {
                    if (state)
                        state.steamFrame = null;
                    preview.destroy();
                    previews.delete(w);
                }, trigger);
            } else if (i === 0 && view.front !== w && preview?.incoming) {
                // Another Dock click can change focus mid-flight.
                view.container.set_child_above_sibling(preview.incoming, null);
                if (preview.badge?.get_parent() === view.container)
                    view.container.set_child_above_sibling(preview.badge, null);
            }
        }
        view.front = active[0];
        const order = [];
        for (const [i, group] of groups.entries()) {
            for (let depth = group.length - 1; depth >= 0; depth--) {
                const w = group[depth];
                // A card click can run before the queued notify::above sync.
                if (w.is_above())
                    continue;
                const actor = w.get_compositor_private();
                if (!actor || !actor.width || !actor.height)
                    continue;
                const state = this._watched.get(w);
                const parking = !preparing && (!w.minimized || state?.parking);
                // Drag and interrupted activation previews hide the real window.
                // Restore it before paint_to_content can bake in zero opacity.
                let preview = previews.get(w);
                preview?.restoreSource();
                if (parking)
                    this._retainFrame(w, actor);
                if (visible.has(w)) {
                    if (!preview) {
                        preview = new Preview(view, actor);
                        previews.set(w, preview);
                    }
                    const target = thumbnail(layout, i - view.offset + reserve, depth,
                        layout.flat ? w.get_frame_rect() : actor);
                    const motion = this._revealAfterOverview || revealingFlat ? Motion.instant :
                        preview.following ? Motion.drop :
                        parking ? Motion.park : preview.clone ? Motion.rearrange : Motion.instant;
                    preview.park(target, motion, state?.steamFrame, trigger);
                    if (preview.clone.get_parent() === layer)
                        order.push(preview.clone);
                }
                if (!preparing && !w.minimized)
                    this._minimize(w, actor);
            }
        }
        const key = JSON.stringify([layout, reserve, shown.map(group => group.map(w => w.get_stable_sequence()))]);
        if (key !== view.key) {
            view.key = key;
            if (this._drag?.view === view)
                this._cancelDrag();
            const inset = layout.flat ? 8 : 0;
            const old = new Map(view.buttons.map(b => [b.stageId, b]));
            view.buttons = shown.map((group, i) => {
                const id = group.map(w => w.get_stable_sequence()).join(',');
                let button = old.get(id);
                if (button && button.width === layout.width - inset &&
                    Math.abs(button.height - layout.height) < 0.01) {
                    old.delete(id);
                    // Keep the slots clickable while the badges move between them.
                    const y = layout.y + (i + reserve) * layout.height;
                    const badge = button.get_first_child();
                    badge.remove_transition('translation-y');
                    badge.translation_y += button.y - y;
                    button.set_position(layout.x + inset, y);
                    const preview = previews.get(group[0]);
                    // The projected preview drives the badge during a flight or vertical slide.
                    if (!preview?.rearrangement?.vertical && !preview?.flight)
                        badge.ease({translation_y: 0, ...Motion.rearrange});
                } else {
                    button = this._button(view, group, i + reserve, inset);
                    button.stageId = id;
                }
                return button;
            });
            for (const button of old.values())
                button.destroy();
        }
        // Restacking the strip damages its whole area on every window move.
        // Keep hit targets above the cards and leave lifted previews alone.
        order.push(...view.buttons);
        const children = layer.get_children();
        if (order.some((actor, i) => children[i] !== actor)) {
            for (const actor of order)
                layer.set_child_above_sibling(actor, null);
        }
    }

    _button(view, group, i, inset) {
        const {layout, layer} = view;
        // Leave the outer edge available for revealing the strip without
        // holding the adjacent card enlarged once the slide is complete.
        const button = new St.Widget({
            reactive: !view.passive, track_hover: !view.passive, accessible_name: group.map(w => w.title).join(', '),
            x: layout.x + inset, y: layout.y + i * layout.height, width: layout.width - inset, height: layout.height,
            layout_manager: new Clutter.FixedLayout(),
        });
        layer.add_child(button);
        const apps = [...new Set(group.map(appFor).filter(Boolean))].slice(0, 4);
        const size = Math.min(36, Math.round(layout.height * 0.23), Math.floor((layout.width - 8) / Math.max(1, apps.length)));
        const row = new St.BoxLayout({opacity: 0});
        button.add_child(row);
        row.x = 8 - inset;
        for (const app of apps)
            row.add_child(app.create_icon_texture(size));
        view.previews.get(group[0])?.attachBadge(row, size);
        if (view.passive || this._workspaceChanged || this._idleViews.has(view.model))
            row.opacity = 255;
        else
            row.ease({opacity: 255, ...Motion.badge});
        if (view.passive)
            return button;
        button.connect('notify::hover', () => {
            for (const w of group)
                view.previews.get(w)?.setHovered(button.hover);
        });
        button.connect('event', (_b, event) => {
            if (this._drag?.group === group)
                return this._event(event);
            const touch = event.type() === Clutter.EventType.TOUCH_BEGIN;
            const press = event.type() === Clutter.EventType.BUTTON_PRESS && event.get_button() === 1;
            if ((!touch && !press) || Main.actionMode !== Shell.ActionMode.NORMAL)
                return Clutter.EVENT_PROPAGATE;
            if (this._drag)
                return Clutter.EVENT_STOP;
            const [x, y] = event.get_coords();
            // Clutter already grabs each touch sequence for its original actor.
            const [inside, bx, by] = row.transform_stage_point(x, y);
            const badge = inside && bx >= 0 && bx < row.width && by >= 0 && by < row.height;
            this._drag = {view, group, x, y, badge,
                slot: touch ? event.get_event_sequence().get_slot() : null,
                grab: touch ? null : global.stage.grab(button)};
            for (const w of group)
                view.previews.get(w)?.setPressed(true);
            return Clutter.EVENT_STOP;
        });
        button.connect('scroll-event', (_b, event) => {
            const direction = event.get_scroll_direction();
            let delta = direction === Clutter.ScrollDirection.UP ? -1 : 1;
            if (direction === Clutter.ScrollDirection.SMOOTH) {
                view.scroll = (view.scroll ?? 0) + event.get_scroll_delta()[1];
                if (Math.abs(view.scroll) < 1)
                    return Clutter.EVENT_STOP;
                delta = Math.sign(view.scroll);
                view.scroll = 0;
            }
            view.offset = Math.max(0, Math.min(view.cardCount - layout.slots, view.offset + delta));
            this._render(view);
            return Clutter.EVENT_STOP;
        });
        return button;
    }

    _event(event) {
        const type = event.type();
        if (type === Clutter.EventType.BUTTON_PRESS ||
            type === Clutter.EventType.KEY_PRESS || type === Clutter.EventType.TOUCH_BEGIN) {
            this._trayAction = null;
            this._dockAction = null;
        }
        if (!this._drag && type !== Clutter.EventType.BUTTON_PRESS)
            return Clutter.EVENT_PROPAGATE;
        if (this._drag && type === Clutter.EventType.KEY_PRESS && event.get_key_symbol() === Clutter.KEY_Escape) {
            this._cancelDrag();
            return Clutter.EVENT_STOP;
        }
        const touch = type === Clutter.EventType.TOUCH_UPDATE || type === Clutter.EventType.TOUCH_END ||
            type === Clutter.EventType.TOUCH_CANCEL;
        if (touch) {
            if (this._drag?.slot !== event.get_event_sequence().get_slot())
                return Clutter.EVENT_PROPAGATE;
            if (type === Clutter.EventType.TOUCH_CANCEL) {
                this._cancelDrag();
                return Clutter.EVENT_STOP;
            }
        } else if (this._drag?.slot != null ||
            ![Clutter.EventType.MOTION, Clutter.EventType.BUTTON_PRESS, Clutter.EventType.BUTTON_RELEASE].includes(type)) {
            return Clutter.EVENT_PROPAGATE;
        }
        const [x, y] = event.get_coords();
        if (this._drag) {
            const {view, group, badge, x: startX, y: startY} = this._drag;
            const w = group[0];
            // Once a drag has started, returning to its origin cancels it.
            const drag = this._drag;
            const moved = drag.moved || Math.hypot(x - startX, y - startY) > (touch ? 16 : 5);
            const lift = moved && (drag.lifted || touch || view.layout.flat ||
                shouldLift(x - startX, y - startY, view.layout));
            if ((type === Clutter.EventType.MOTION || type === Clutter.EventType.TOUCH_UPDATE) && moved) {
                if (lift) {
                    view.previews.get(w)?.drag(x, y, drag);
                    drag.lifted = true;
                }
                if (!drag.moved) {
                    drag.moved = true;
                    for (const member of group)
                        view.previews.get(member)?.setPressed(false, !lift && member === w);
                }
            }
            if (type === Clutter.EventType.TOUCH_END ||
                (type === Clutter.EventType.BUTTON_RELEASE && event.get_button() === 1)) {
                const drop = lift && pastStrip(x, view.layout, touch) && monitorFor(x, y) === view.monitor;
                this._cancelDrag(drop);
                const shift = !!(event.get_state() & Clutter.ModifierType.SHIFT_MASK);
                const stack = view.model.groupOf(w);
                if (!stack)
                    return Clutter.EVENT_STOP;
                if (!moved && !shift && badge && stack.length > 1 &&
                    stack.every(win => appFor(win) === appFor(w))) {
                    view.expanded = view.expanded === stack ? null : stack;
                    this._render(view);
                    return Clutter.EVENT_STOP;
                }
                if (drop) {
                    const area = Main.layoutManager.getWorkAreaForMonitor(view.monitor.index);
                    const rect = w.get_frame_rect();
                    if (w.allows_move() && !w.is_maximized()) {
                        const offset = pullOffset(rect);
                        const left = Math.max(area.x, Math.min(x - offset.x, area.x + area.width - rect.width));
                        const top = Math.max(area.y, Math.min(y - offset.y, area.y + area.height - rect.height));
                        w.move_frame(true, Math.round(left), Math.round(top));
                    }
                }
                if (!moved || drop)
                    this._activate(view, w, drop || shift);
            }
            return Clutter.EVENT_STOP;
        }
        if (type === Clutter.EventType.BUTTON_PRESS && event.get_button() === 1 &&
            Main.actionMode === Shell.ActionMode.NORMAL) {
            const target = global.stage.get_event_actor(event);
            const view = this._views.get(monitorFor(x, y)?.index);
            // A fullscreen surface can disappear for one frame during a mode
            // change. Its click must never turn into a show-desktop action.
            if (view && !view.fullscreen && !view.monitor.inFullscreen &&
                (target === global.stage || Main.layoutManager._backgroundGroup.contains(target))) {
                if (view.expanded) {
                    view.expanded = null;
                    this._render(view);
                } else {
                    this._activate(view, view.model.active ? null : view.model.recent[0]?.[0]);
                }
                return Clutter.EVENT_STOP;
            }
        }
        return Clutter.EVENT_PROPAGATE;
    }

    _cancelDrag(drop = false) {
        if (!this._drag)
            return;
        const {grab, view, group, lifted} = this._drag;
        this._drag = null;
        grab?.dismiss();
        if (!lifted) {
            for (const w of group)
                view.previews.get(w)?.setPressed(false);
        }
        const preview = view.previews.get(group[0]);
        if (lifted && preview?.source && preview.pull && !drop)
            preview.cancelPull();
    }

    _activate(view, window, join = false) {
        if (join || !window || !view.model.active)
            view.offset = 0;
        view.expanded = null;
        if (join)
            view.model.join(window);
        else
            view.model.select(window ? view.model.groupOf(window) : null, window);
        this._render(view, window && !join ? 'card' : null);
        window?.activate(global.get_current_time());
    }

    _followWindow() {
        const moving = this._moving;
        const {window: w, view, initial} = moving;
        const [x, y] = global.get_pointer();
        const actor = w.get_compositor_private();
        if (!actor || !actor.width || !actor.height)
            return;
        if (!moving.anchor || moving.snapped) {
            const moved = w.get_buffer_rect();
            if (w.is_maximized() || (moved.x === initial.x && moved.y === initial.y))
                return;
            moving.anchor = dragAnchor(initial, moved, x, y);
            // Mutter can hold the first move flush against the work area.
            // Re-read the grip when the edge releases, before shrinking.
            const rect = w.get_frame_rect();
            moving.snapped = rect.x === view.area.x ||
                rect.x + rect.width === view.area.x + view.area.width;
        }
        if (moving.x === x && moving.y === y && moving.width === actor.width && moving.height === actor.height)
            return;
        Object.assign(moving, {x, y, width: actor.width, height: actor.height});
        const layout = strip(view.area, view.model.recent.length + 1);
        const card = thumbnail(layout, 0, 0, actor);
        const frame = monitorFor(x, y) === view.monitor &&
            !view.previews.has(w) && !w.is_maximized() &&
            dragFrame(bounds(actor), card, x, y, moving.anchor, layout);
        if (frame) {
            moving.snapped = false;
            moving.preview ??= new Preview(view, actor);
            moving.preview.follow(frame);
        } else {
            moving.preview?.destroy();
            moving.preview = null;
        }
        // Make room before the dragged window reaches card size.
        const reserve = !!frame;
        if (reserve !== !!moving.reserve) {
            moving.reserve = reserve;
            this._queue();
        }
    }

    _endMove() {
        if (!this._moving)
            return;
        global.stage.disconnect(this._moving.update);
        this._moving.preview?.destroy();
        this._moving = null;
    }

    _dropWindow(w) {
        const moving = this._moving;
        this._queue();
        if (moving?.window !== w)
            return;
        const {view, rect} = moving;
        const [x, y] = global.get_pointer();
        const layout = strip(view.area, view.model.recent.length + 1);
        const current = w.get_frame_rect();
        // Escape restores the original rectangle before grab-op-end.
        if (!view.model.canSeparate(w) || monitorFor(x, y) !== view.monitor ||
            x > layout.x + layout.width || (current.x === rect.x && current.y === rect.y)) {
            this._endMove();
            return;
        }
        if (moving.preview) {
            view.previews.set(w, moving.preview);
            moving.preview = null;
        }
        this._endMove();
        if (!view.model.returnStack(w))
            view.offset = 0;
        // Mutter commits side tiling before emitting grab-op-end.
        if (w.maximized_vertically && !w.maximized_horizontally)
            w.unmaximize();
        view.model.separate(w);
        this._render(view);
        w.move_frame(false, rect.x, rect.y);
        view.model.active?.[0].activate(global.get_current_time());
    }

    _retainFrame(w, actor) {
        // The XWayland Steam client replaces its buffer with solid white
        // after minimization. Steam games have their own steam_app_* classes.
        const state = this._watched.get(w);
        if (state && !state.steamFrame && w.get_client_type() === Meta.WindowClientType.X11 &&
            w.get_wm_class()?.toLowerCase() === 'steam') {
            try {
                state.steamFrame = actor.paint_to_content(null);
            } catch (error) {
                console.warn(`[StageManager] Cannot retain Steam frame: ${error}`);
            }
        }
    }

    _minimize(w, actor) {
        this._owned.add(w);
        Main.wm.skipNextEffect(actor);
        w.minimize();
    }

    _restore(w, selected = false) {
        if ((this._owned.delete(w) || selected) && w.minimized) {
            const actor = w.get_compositor_private();
            if (actor)
                Main.wm.skipNextEffect(actor);
            w.unminimize();
        }
    }

    _canSuspend(view) {
        return view.workspace && view.cardCount && !view.autoHide && !view.watch && !view.focusTimer &&
            this._drag?.view !== view && this._moving?.view !== view &&
            !view.container.get_n_children() && view.layer.translation_x === 0;
    }

    _matches(view, windows) {
        const {model, layout, monitor} = view;
        return model.groups.flat().length === windows.length && windows.every(w =>
            model.active?.includes(w) ? !w.minimized && !coversMonitor(w, monitor) && !blocksStrip(w, layout)
                : w.minimized && model.groupOf(w));
    }

    _suspend(view) {
        // Unmapping drops the offscreen textures. Keep the subtree mapped but
        // skip both painting and hit testing until its workspace is selected.
        Shell.util_set_hidden_from_pick(view.base, true);
        view.base.opacity = 0;
        this._idleViews.set(view.model, view);
    }

    _removeView(index, switching = false) {
        const view = this._views.get(index);
        if (!view)
            return;
        if (switching && this._canSuspend(view)) {
            this._suspend(view);
            this._views.delete(index);
            return;
        }
        if (view === this._moving?.view)
            this._endMove();
        if (view === this._drag?.view)
            this._cancelDrag();
        this._views.delete(index);
        this._destroyView(view);
    }

    _destroyView(view) {
        view.warmup?.destroy();
        for (const preview of view.previews.values())
            preview.destroy();
        if (view.watch)
            GLib.source_remove(view.watch);
        if (view.focusTimer)
            GLib.source_remove(view.focusTimer);
        view.edge.destroy();
        view.base.destroy();
        view.container.destroy();
    }

    _clearViews() {
        if (this._timerLookup)
            GLib.source_remove(this._timerLookup);
        this._timerLookup = 0;
        if (this._neighbors)
            GLib.source_remove(this._neighbors);
        this._neighbors = 0;
        for (const layer of this._workspaceLayers)
            layer.destroy();
        for (const view of this._idleViews.values())
            this._destroyView(view);
        this._idleViews.clear();
        for (const index of this._views.keys())
            this._removeView(index);
    }

    _stop() {
        if (!this._signals)
            return;
        if (this._beforePaint)
            global.compositor.get_laters().remove(this._beforePaint);
        this._beforePaint = 0;
        if (this._idle)
            GLib.source_remove(this._idle);
        this._idle = 0;
        for (const [obj, id] of this._signals)
            obj.disconnect(id);
        this._signals = null;
        this._trayAction = null;
        this._dockAction = null;
        this._waitingForFocus = false;
        this._switcher.clear();
        this._switcher = null;
        this._altTabTarget = null;
        this._endMove();
        for (const w of this._watched.keys())
            this._unwatch(w);
        this._clearViews();
        this._desktop.destroy();
        this._desktop = null;
        for (const w of this._owned)
            this._restore(w);
        this._states.clear();
    }

    disable() {
        this._stop();
        this._indicator.quickSettingsItems.forEach(item => item.destroy());
        this._indicator.destroy();
        this._indicator = null;
        this._settings = null;
    }
}
