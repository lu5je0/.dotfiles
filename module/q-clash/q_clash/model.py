"""Interactive state shared by the input handler and the terminal renderer."""

import curses
from collections import deque
from time import monotonic

MODES = ("rule", "global", "direct")
BUILTIN_TYPES = {"Direct", "Pass", "PassRule", "Reject", "RejectDrop", "Compatible", "Dns"}
TABS = {"1": "groups", "2": "connections", "3": "providers"}
ENTER = ("\n", "\r", curses.KEY_ENTER)
UP = ("k", curses.KEY_UP)
DOWN = ("j", curses.KEY_DOWN)


def destination(conn):
    data = conn.get("metadata", {})
    host = data.get("host") or data.get("destinationIP") or "?"
    port = data.get("destinationPort")
    return f"{host}:{port}" if port else host


def chain(conn):
    return " → ".join(reversed(conn.get("chains") or []))


class State:
    def __init__(self, commands):
        self.commands = commands
        self.mode = "?"
        self.proxies = {}
        self.providers = {}
        self.provider = None
        self.groups = []
        self.group = self.node = self.connection = None
        self.focus = "groups"
        self.filter = ""
        self.searching = False
        self.sorted = True
        self.popup = None
        self.mode_index = 0
        self.delays = {}
        self.pending = set()
        self.test_group = ""
        self.test_total = self.test_failed = 0
        self.connections = {}
        self.stats = None
        self.rates = deque(maxlen=50)
        self.error = self.stats_error = self.warning = ""
        self.busy = self.message = ""
        self.until = 0

    @property
    def current(self):
        return self.proxies.get(self.group, {})

    def delay(self, name):
        if name in self.delays:
            ms, expires = self.delays[name]
            if monotonic() < expires:
                return ms
            del self.delays[name]
        history = self.proxies.get(name, {}).get("history")
        return history[-1].get("delay") if history else None

    def delay_order(self, name):
        return self.delay(name) or float("inf")

    def is_proxy_node(self, name):
        item = self.proxies.get(name, {})
        return "all" not in item and "type" in item and item["type"] not in BUILTIN_TYPES

    @property
    def progress(self):
        if not self.pending:
            return ""
        return f"测速 {self.test_total - len(self.pending)}/{self.test_total} · {self.test_group}"

    def test_nodes(self, whole_group):
        if self.busy or self.pending:
            return
        if not whole_group:
            if self.node:
                provider = self.proxies.get(self.node, {}).get("provider-name")
                self.submit("测速中…", "delay", self.node, provider)
            return
        active = self.current.get("now")
        names = sorted(self.current["all"], key=lambda name: (name != active, self.delay_order(name)))
        targets = {name: self.proxies.get(name, {}).get("provider-name") for name in names}
        if not targets:
            self.notice("该组没有节点")
            return
        self.test_group = self.group
        self.pending = set(targets)
        self.test_total = len(targets)
        self.test_failed = 0
        self.commands.put(("group_delay", targets))

    def rows(self, panel):
        query = self.filter.casefold() if panel == self.focus else ""
        if panel == "connections":
            return [key for key, conn in self.connections.items()
                    if not query or query in f"{destination(conn)} {chain(conn)} {conn.get('rule', '')}".casefold()]
        if panel == "groups":
            names = self.groups
        elif panel == "providers":
            names = self.providers
        else:
            names = list(self.current.get("all", []))
            if self.sorted:
                positions = [i for i, name in enumerate(names) if self.is_proxy_node(name)]
                nodes = sorted((names[i] for i in positions), key=self.delay_order)
                for i, node in zip(positions, nodes):
                    names[i] = node
        return [name for name in names if query in name.casefold()]

    def selected(self, panel):
        return {"groups": self.group, "nodes": self.node,
                "providers": self.provider, "connections": self.connection}[panel]

    def reconcile(self):
        groups = self.rows("groups")
        if self.group not in groups:
            self.group = groups[0] if groups else None
            self.node = None
        nodes = self.rows("nodes")
        if self.node not in nodes:
            active = self.current.get("now")
            self.node = active if active in nodes else next(iter(nodes), None)
        connections = self.rows("connections")
        if self.connection not in connections:
            self.connection = next(iter(connections), None)
        providers = self.rows("providers")
        if self.provider not in providers:
            self.provider = next(iter(providers), None)

    def notice(self, message):
        self.message = message
        self.until = monotonic() + 4

    def update(self, event, data):
        if event == "snapshot":
            self.error = ""
            self.mode = data["mode"]
            self.proxies = data["proxies"]
            self.groups = data["groups"]
            self.providers = data["providers"]
            self.warning = data["warning"]
        elif event == "updating":
            self.busy = data
        elif event == "error":
            self.error = data
        elif event == "stats_error":
            self.stats_error = data
            self.stats = None
            self.connections = {}
            self.rates.clear()
        elif event == "stats":
            self.stats_error = ""
            now, stats = data
            totals = (stats.get("downloadTotal", 0), stats.get("uploadTotal", 0))
            if self.stats and now > self.stats[0]:
                elapsed = now - self.stats[0]
                self.rates.append(tuple(max(0, a - b) / elapsed for a, b in zip(totals, self.stats[1])))
            self.stats = (now, totals)
            self.connections = {c["id"]: c for c in stats.get("connections") or []}
        elif event == "delay":
            # Keep manual measurements visible until provider history catches up.
            expires = monotonic() + 60
            self.delays.update({name: (ms, expires) for name, ms in data.items()})
            if self.pending:
                self.pending.difference_update(data)
                self.test_failed += sum(not ms for ms in data.values())
                if not self.pending:
                    summary = f"{self.test_group} 测速完成 · 共 {self.test_total} 个"
                    if self.test_failed:
                        summary += f" · {self.test_failed} 个失败"
                    self.notice(summary)
        elif event == "done":
            self.busy = ""
            self.notice(data)
        self.reconcile()

    def submit(self, label, *job):
        if self.busy:
            return
        self.busy = label
        self.commands.put(job)

    def switch(self, panel):
        self.focus = panel
        self.searching = False
        self.filter = ""
        self.reconcile()

    def move(self, delta):
        names = self.rows(self.focus)
        if not names:
            return
        selected = self.selected(self.focus)
        item = names[max(0, min(len(names) - 1, names.index(selected) + delta))]
        if self.focus == "groups":
            self.group, self.node = item, None
        elif self.focus == "nodes":
            self.node = item
        elif self.focus == "providers":
            self.provider = item
        else:
            self.connection = item
        self.reconcile()

    def key(self, key, page):
        if self.popup == "help":
            self.popup = None
        elif self.popup == "mode":
            if key in UP + DOWN:
                self.mode_index = (self.mode_index + (1 if key in DOWN else -1)) % len(MODES)
            elif key in ENTER:
                mode = MODES[self.mode_index]
                if mode != self.mode:
                    self.submit("切换模式…", "mode", mode)
                self.popup = None
            elif key in ("q", "\x1b", "m"):
                self.popup = None
        elif key in ("\t", curses.KEY_BTAB) or (not self.searching and key in ("H", "L")):
            tabs = tuple(TABS.values())
            current = "groups" if self.focus == "nodes" else self.focus
            step = 1 if key in ("\t", "L") else -1
            self.switch(tabs[(tabs.index(current) + step) % len(tabs)])
        elif self.searching:
            if key in ENTER:
                self.searching = False
            elif key == "\x1b":
                self.searching = False
                self.filter = ""
            elif key in (curses.KEY_BACKSPACE, "\b", "\x7f"):
                self.filter = self.filter[:-1]
            elif isinstance(key, str) and key.isprintable():
                self.filter += key
            self.reconcile()
        elif key == "q":
            return False
        elif key == "?":
            self.popup = "help"
        elif key == "r":
            self.submit("刷新中…", "refresh")
        elif key == "m" and self.mode in MODES and not self.error:
            self.mode_index = MODES.index(self.mode)
            self.popup = "mode"
        elif key == "/":
            self.searching = True
        elif key == "\x1b" and self.filter:
            self.filter = ""
            self.reconcile()
        elif key in TABS:
            self.switch(TABS[key])
        elif key in UP + DOWN:
            self.move(-1 if key in UP else 1)
        elif key in ("g", "G", curses.KEY_PPAGE, curses.KEY_NPAGE, curses.KEY_HOME, curses.KEY_END):
            count = len(self.rows(self.focus))
            self.move({curses.KEY_PPAGE: -page, curses.KEY_NPAGE: page, "g": -count,
                       curses.KEY_HOME: -count}.get(key, count))
        elif key in ("\x1b", "h", curses.KEY_LEFT):
            self.switch("groups")
        elif self.focus == "providers":
            if not self.error and self.provider and key in ("u", "U"):
                names = tuple(self.providers) if key == "U" else (self.provider,)
                self.submit("正在更新订阅…", "update", names)
        elif self.focus in ("groups", "nodes"):
            if key in ("l", curses.KEY_RIGHT) or (self.focus == "groups" and key in ENTER):
                if self.group:
                    self.switch("nodes")
            elif key == "s":
                self.sorted = not self.sorted
            elif self.group and key in ("t", "T"):
                self.test_nodes(whole_group=key == "T" or self.focus == "groups")
            elif key in ENTER and self.node and not self.error:
                if self.current.get("type") != "Selector":
                    self.notice("该组自动选择节点，无法手动切换")
                elif self.node == self.current.get("now"):
                    self.notice("当前已使用该节点")
                else:
                    self.submit("切换节点…", "select", self.group, self.node)
        return True
