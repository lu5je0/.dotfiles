import curses
import os
import unicodedata
from datetime import datetime
from queue import Empty
from time import monotonic

from .ime import disable_ime
from .model import MODES, State, chain, destination


def width(char):
    if unicodedata.combining(char):
        return 0
    return 2 if unicodedata.east_asian_width(char) in "WF" else 1


def fit(text, size):
    """Clip by terminal cells and keep control characters out of the screen."""
    cells = 0
    result = []
    for char in str(text):
        char = char if char.isprintable() else " "
        length = width(char)
        if cells + length > size:
            while result and cells >= size:
                cells -= width(result.pop())
            if size:
                result.append("…")
                cells += 1
            break
        result.append(char)
        cells += length
    return "".join(result) + " " * (size - cells)


def amount(value):
    for unit in ("B", "KiB", "MiB", "GiB", "TiB"):
        if value < 1024 or unit == "TiB":
            return f"{value:.0f} B" if unit == "B" else f"{value:.1f} {unit}"
        value /= 1024


def updated_at(provider):
    value = provider.get("updatedAt")
    if not value or value.startswith("0001-"):
        return "—"
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00")).astimezone().strftime("%Y-%m-%d %H:%M")
    except (ValueError, OverflowError, OSError):
        return "—"


def subscription_usage(provider):
    info = provider.get("subscriptionInfo") or {}
    used = (info.get("Upload") or 0) + (info.get("Download") or 0)
    total = info.get("Total")
    if not total and not used:
        return "—"
    return f"{amount(used)} / {amount(total) if total else '—'}"


def expires_on(provider):
    expires = (provider.get("subscriptionInfo") or {}).get("Expire")
    if not expires:
        return "—"
    try:
        return datetime.fromtimestamp(expires).strftime("%Y-%m-%d")
    except (ValueError, OverflowError, OSError):
        return "—"


def spark(values):
    peak = max(values, default=0) or 1
    return "".join("▁▂▃▄▅▆▇█"[round(v * 7 / peak)] for v in values)


def palette():
    colors = {
        "line": (67, 6), "accent": (81, 6), "dim": (245, 7),
        "good": (79, 2), "up": (147, 5), "bad": (210, 1), "warn": (221, 3),
        "pick": (16, 0), "hold": (153, 7),
    }
    result = {"normal": 0, "bold": curses.A_BOLD}
    has_color = curses.has_colors()
    background = curses.COLOR_BLACK
    if has_color:
        try:
            curses.use_default_colors()
            background = -1
        except curses.error:
            pass
    has_color = has_color and not os.getenv("NO_COLOR")
    for i, (name, (full, basic)) in enumerate(colors.items(), 1):
        if has_color and i < curses.COLOR_PAIRS:
            fg = full if curses.COLORS >= 256 else basic
            bg = background
            if name == "pick":
                bg = 81 if curses.COLORS >= 256 else curses.COLOR_CYAN
            elif name == "hold":
                bg = 24 if curses.COLORS >= 256 else curses.COLOR_BLUE
            curses.init_pair(i, fg, bg)
            result[name] = curses.color_pair(i)
        else:
            result[name] = curses.A_REVERSE if name == "pick" else 0
    return result


HELP = [
    "单击选中 · 双击节点切换 · 滚轮移动",
    "1 / 2 / 3 策略组 / 连接列表 / 订阅",
    "u / U     订阅页更新选中项 / 全部订阅",
    "H/Shift+Tab 上一页  L/Tab 下一页  h l 切栏",
    "j k / ↑ ↓ 移动    g G 首尾    PgUp PgDn 翻页",
    "Enter     进入组或应用节点",
    "/         筛选当前列表，Enter 保留，Esc 清除",
    "s         按延迟排序或恢复原顺序",
    "t         左栏测整组，右栏测单个节点",
    "T         在任一栏测整组",
    "m         选择模式，Enter 或点击模式应用",
    "r         刷新    q 退出    任意键关闭帮助",
]


class View:
    def __init__(self, screen, server, state):
        self.screen, self.server, self.state = screen, server, state
        self.styles = palette()
        self.offsets = {}
        self.last_click = None

    def put(self, y, x, size, text, style="normal", bold=False, action=None):
        size = min(size, self.w - x)
        if size <= 0 or x < 0 or not 0 <= y < self.h:
            return
        attr = self.styles[style] | (curses.A_BOLD if bold else 0)
        try:
            self.screen.addstr(y, x, fit(text, size), attr)
        except curses.error:
            # The last cell and a resize during painting can both return ERR.
            pass
        if action:
            self.hits.append((y, x, x + size, action))

    def box(self, y, x, height, size, title, active):
        style = "accent" if active else "line"
        self.put(y, x, size, "╭" + "─" * (size - 2) + "╮", style)
        self.put(y + height - 1, x, size, "╰" + "─" * (size - 2) + "╯", style)
        for i in range(y + 1, y + height - 1):
            self.put(i, x, 1, "│", style)
            self.put(i, x + size - 1, 1, "│", style)
        label = f" {title} "
        self.put(y, x + 2, min(size - 4, sum(map(width, label))), label, style, True)

    def header(self):
        st = self.state
        self.put(0, 1, 9, "Q·CLASH", "accent", True)
        for x, label, key, active in [(11, " 1 策略 ", "1", st.focus in ("groups", "nodes")),
                                      (20, " 2 连接 ", "2", st.focus == "connections"),
                                      (29, " 3 订阅 ", "3", st.focus == "providers")]:
            self.put(0, x, 8, label, "pick" if active else "dim", True, key)
        host = self.server.split("://")[-1]
        if len(host) <= self.w - 62:
            self.put(0, 39, self.w - 62, host, "dim")
        status = "离线" if st.error else "在线" if st.mode != "?" else "连接中"
        self.put(0, self.w - 22, 9, "● " + status, "bad" if st.error else "good")
        self.put(0, self.w - 13, 12, f" m {st.mode.upper()} ▾", "hold", True, "m")
        for i, (label, color) in enumerate([("↓ 下载", "good"), ("↑ 上传", "up")]):
            rate = amount(st.rates[-1][i]) + "/s" if st.rates else "—"
            total = amount(st.stats[1][i]) if st.stats else "—"
            self.put(1 + i, 1, 7, label, color)
            self.put(1 + i, 8, 14, rate, color, True)
            size = min(50, self.w - 45)
            graph = spark([row[i] for row in st.rates][-size:])
            self.put(1 + i, 23, size, graph.rjust(size, "·"), color)
            self.put(1 + i, 25 + size, 19, f"累计 {total}", "dim")
        if self.w >= 110:
            self.put(1, self.w - 14, 13, f"{len(st.groups)} 策略组", "accent")
            self.put(2, self.w - 14, 13, f"{len(st.connections)} 连接", "accent")

    def provider_row(self, y, name=None, color=None):
        header = name is None
        provider = {} if header else self.state.providers[name]
        columns = [
            (8, "节点数" if header else str(len(provider.get("proxies") or []))),
            (19, "上次更新" if header else updated_at(provider)),
        ]
        if self.w >= 94:
            columns.append((26, "已用 / 总量" if header else subscription_usage(provider)))
        columns.append((12, "到期日" if header else expires_on(provider)))
        x = self.w - 10 - sum(size for size, _ in columns)
        self.put(y, 2, x - 3, "订阅名称" if header else name, color or ("accent" if header else "bold"))
        for size, value in columns:
            self.put(y, x, size, value, color or ("accent" if header else "normal"))
            x += size
        if not header:
            self.put(y, x, 8, "  更新  ", "hold", action=("update", name))

    def panel(self, panel, x, size):
        st = self.state
        active = panel == st.focus
        items = st.rows(panel)
        selected = st.selected(panel)
        index = items.index(selected) if selected in items else -1
        position = f"{index + 1}/{len(items)}"
        if panel == "groups":
            title = f"策略组  {position}"
        elif panel == "nodes":
            title = f"{position}  {st.group or '节点'} · {st.current.get('type', '—')}"
            if st.sorted and sum(st.is_proxy_node(name) for name in items) > 1:
                title = "延迟 ↑  " + title
        elif panel == "providers":
            title = f"订阅组  {position}"
        else:
            title = f"活动连接  {position}"
        self.box(3, x, self.h - 6, size, title, active)
        start = max(0, min(self.offsets.get(panel, 0), index, max(0, len(items) - self.page)))
        start = max(start, index - self.page + 1)
        self.offsets[panel] = start
        left, space = x + 1, size - 2
        if panel == "providers":
            self.provider_row(4)
        if not items:
            empty = "暂无 HTTP 订阅" if panel == "providers" else "暂无数据"
            self.put(5, left + 1, space - 2, "没有匹配项" if st.filter else empty, "dim")
        for y, item in enumerate(items[start:start + self.page], 5 if panel == "providers" else 4):
            color = ("pick" if active else "hold") if item == selected else None
            self.put(y, left, space, "", color or "normal", action=(panel, item))
            if panel == "groups":
                split = 17 if space >= 33 else space
                self.put(y, left, split, " " + item, color or "normal", item == selected)
                if split < space:
                    now = st.proxies[item].get("now") or "—"
                    self.put(y, left + split, space - split, "› " + now, color or "dim")
            elif panel == "nodes":
                current = item == st.current.get("now")
                proto = st.proxies.get(item, {}).get("type", "")
                ms = st.delay(item)
                if item in st.pending:
                    latency, tone = "        …", "accent"
                elif ms is None and item not in st.delays:
                    latency, tone = "        —", "dim"
                elif not ms:
                    latency, tone = "     超时" if ms == 0 else "     失败", "bad"
                else:
                    latency = f"{ms:6} ms"
                    tone = "bad" if ms >= 500 else "warn" if ms >= 200 else "good"
                tail = 24 if space >= 52 else 10
                if current:
                    self.put(y, left + 1, 1, "●", color or "good")
                self.put(y, left + 3, space - tail - 3, item, color or ("good" if current else "normal"), current)
                if tail > 10:
                    self.put(y, left + space - tail, 13, proto, color or "dim")
                self.put(y, left + space - 10, 9, latency, color or tone)
            elif panel == "providers":
                self.provider_row(y, item, color)
            else:
                conn = st.connections[item]
                split = space - 26
                if space >= 85:
                    split -= 24
                    self.put(y, left + split, 23, (conn.get("chains") or ["—"])[0], color or "accent")
                self.put(y, left + 1, split - 2, destination(conn), color or "normal")
                for offset, arrow, field, tone in [(26, "↓", "download", "good"), (13, "↑", "upload", "up")]:
                    self.put(y, left + space - offset, 13, arrow + " " + amount(conn.get(field, 0)), color or tone)
            if color == "pick" and self.styles["pick"] == curses.A_REVERSE:
                self.put(y, left, 1, "▌", "pick")

    def footer(self):
        st = self.state
        if st.focus == "connections":
            conn = st.connections.get(st.connection, {})
            detail = f"{conn.get('rule', '')}  {chain(conn)}"
        elif st.focus == "providers":
            usage = subscription_usage(st.providers.get(st.provider, {}))
            detail = f"流量  {usage}  ·  {st.provider}" if st.provider else ""
        else:
            detail = f"当前  {st.group or '—'}"
            seen = set()
            node = st.current.get("now")
            while node and node not in seen:
                seen.add(node)
                detail += " → " + node
                node = st.proxies.get(node, {}).get("now")
        self.put(self.h - 3, 1, self.w - 2, detail, "good")
        issue = st.error or st.stats_error or st.warning
        info = st.busy or (st.message if monotonic() < st.until else "") or st.progress or issue
        if st.searching or st.filter:
            info = f"/ {st.filter}{'▏' if st.searching else ''}    Esc 清除  {info}"
        if not info:
            if st.focus == "providers":
                info = "点击行尾更新 · u 更新选中订阅 · U 更新全部订阅"
            elif st.focus == "connections":
                info = "按 / 搜索目标、代理或规则"
            else:
                info = "单击选中 · 双击节点切换 · 滚轮移动"
        self.put(self.h - 2, 1, self.w - 2, info, "warn" if issue or st.busy or st.pending or "失败" in info else "dim")
        buttons = [("/", "搜索"), ("r", "刷新")]
        if st.focus == "groups":
            buttons += [("t", "整组测速"), ("s", "排序")]
        elif st.focus == "nodes":
            buttons += [("t", "测速"), ("T", "整组"), ("s", "排序")]
        elif st.focus == "providers":
            buttons += [("u", "更新"), ("U", "全部更新")]
        buttons += [("?", "帮助"), ("q", "退出")]
        x = 1
        for key, label in buttons:
            size = 17 if len(label) == 4 else 8
            self.put(self.h - 1, x, size, f" {key} {label} ", "hold", action=key)
            x += size + 1

    def popup(self):
        st = self.state
        help_page = st.popup == "help"
        title = "快捷键" if help_page else "切换模式 · Esc 取消"
        lines = HELP if help_page else ["rule    按规则", "global  全局代理", "direct  全部直连"]
        size, height = (54 if help_page else 32), len(lines) + 2
        x, y = (self.w - size) // 2, (self.h - height) // 2
        self.hits.clear()
        self.box(y, x, height, size, title, True)
        for i, line in enumerate(lines):
            if help_page:
                self.put(y + i + 1, x + 1, size - 2, "  " + line)
            else:
                prefix = " ● " if st.mode == MODES[i] else "   "
                self.put(y + i + 1, x + 1, size - 2, prefix + line,
                         "pick" if i == st.mode_index else "normal", action=("mode", i))

    def draw(self):
        self.h, self.w = self.screen.getmaxyx()
        self.page = self.h - (9 if self.state.focus == "providers" else 8)
        self.hits = []
        self.screen.erase()
        self.small = self.h < 14 or self.w < 64
        if self.small:
            self.put(0, 0, self.w, "q-clash · 请放大至 64 × 14 · q 退出")
        else:
            self.header()
            self.split = max(21, min(48, self.w * 36 // 100))
            if self.state.focus in ("connections", "providers"):
                self.panel(self.state.focus, 0, self.w)
            else:
                self.panel("groups", 0, self.split)
                self.panel("nodes", self.split, self.w - self.split)
            self.footer()
            if self.state.popup:
                self.popup()
        self.screen.refresh()

    def mouse(self, x, y, flags):
        st = self.state
        if self.small:
            return True
        if flags & (curses.BUTTON4_PRESSED | getattr(curses, "BUTTON5_PRESSED", 0)):
            self.last_click = None
            if not st.popup and 3 <= y < self.h - 3:
                if st.focus in ("groups", "nodes"):
                    panel = "groups" if x < self.split else "nodes"
                    if panel != st.focus:
                        st.searching = False
                        st.switch(panel)
                delta = -3 if flags & curses.BUTTON4_PRESSED else 3
                self.offsets[st.focus] += delta
                st.move(delta)
            return True
        if not flags & (curses.BUTTON1_PRESSED | curses.BUTTON1_CLICKED | curses.BUTTON1_DOUBLE_CLICKED):
            return True
        hit = next((action for row, start, end, action in reversed(self.hits) if row == y and start <= x < end), None)
        previous, self.last_click = self.last_click, None
        if st.popup:
            if hit:
                st.mode_index = hit[1]
                return st.key("\n", self.page)
            st.popup = None
        elif hit:
            st.searching = False
            if isinstance(hit, str):
                return st.key(hit, self.page)
            panel, item = hit
            if panel == "update":
                st.provider = item
                return st.key("u", self.page)
            if st.focus != panel:
                st.switch(panel)
            if panel == "groups":
                st.group, st.node = item, None
            elif panel == "nodes":
                st.node = item
                click = (st.group, item, y)
                now = monotonic()
                if flags & curses.BUTTON1_DOUBLE_CLICKED or (
                    previous and previous[0] == click and now - previous[1] <= 0.4
                ):
                    return st.key("\n", self.page)
                self.last_click = (click, now)
            elif panel == "providers":
                st.provider = item
            else:
                st.connection = item
            st.reconcile()
        return True


def run(screen, server, commands, events):
    with disable_ime(screen):
        event_loop(screen, server, commands, events)


def event_loop(screen, server, commands, events):
    try:
        curses.curs_set(0)
    except curses.error:
        pass
    curses.set_escdelay(35)
    curses.mouseinterval(0)
    curses.mousemask(curses.ALL_MOUSE_EVENTS)
    state = State(commands)
    view = View(screen, server, state)
    dirty = True
    while True:
        while True:
            try:
                state.update(*events.get_nowait())
                dirty = True
            except Empty:
                break
        if state.message and monotonic() >= state.until:
            state.message = ""
            dirty = True
        if dirty:
            view.draw()
            dirty = False
        screen.timeout(30 if state.pending else 120)
        try:
            key = screen.get_wch()
            dirty = True
            if key == curses.KEY_MOUSE:
                _, x, y, _, flags = curses.getmouse()
                if not view.mouse(x, y, flags):
                    break
            elif key != curses.KEY_RESIZE:
                view.last_click = None
                if view.small and key != "q":
                    continue
                if not state.key(key, view.page):
                    break
        except curses.error:
            continue
