import curses
import io
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from queue import Queue
from threading import Event
from unittest.mock import Mock, call, patch
from urllib.parse import quote

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from q_clash.api import Controller, Error
from q_clash.app import start_group_delay, update_providers
from q_clash.model import State
from q_clash.ui import View, fit, palette


class ControllerTests(unittest.TestCase):
    def setUp(self):
        self.api = Controller("http://router:9090", "test-secret")
        self.api.connection = Mock()
        self.conn = self.api.connection.return_value

    def reply(self, *responses):
        fixtures = []
        for status, body in responses:
            response = io.BytesIO(json.dumps(body).encode())
            response.status = status
            fixtures.append(response)
        self.conn.getresponse.side_effect = fixtures

    def test_auth_and_writes(self):
        self.reply((204, None), (204, None))
        self.api.select("组 / A", "节点 1")
        self.api.set_mode("global")
        calls = self.conn.request.call_args_list
        method, path, body, headers = calls[0].args
        self.assertEqual(headers["Authorization"], "Bearer test-secret")
        self.assertEqual((method, path), ("PUT", "/proxies/" + quote("组 / A", safe="")))
        self.assertEqual(json.loads(body), {"name": "节点 1"})
        self.assertEqual(calls[1].args[:2], ("PATCH", "/configs"))
        self.assertEqual(json.loads(calls[1].args[2]), {"mode": "global"})

    def test_provider_nodes(self):
        group = {"name": "自动", "all": ["A", "B"], "now": "A", "type": "Selector"}
        provider = {"vehicleType": "HTTP", "proxies": [{"name": "A", "type": "VMess"}]}
        internal = {"vehicleType": "Compatible", "proxies": [{"name": "B", "type": "Direct"}]}
        self.reply((200, {"mode": "rule"}), (200, {"proxies": [group, {"name": "GLOBAL", "all": ["自动"]}]}),
                   (200, {"providers": {"p": provider, "group": internal}}))
        snapshot = self.api.snapshot()
        self.assertEqual(snapshot["groups"], ["自动", "GLOBAL"])
        self.assertEqual(snapshot["proxies"]["A"]["type"], "VMess")
        self.assertEqual(snapshot["proxies"]["B"]["type"], "Direct")
        self.assertEqual(snapshot["providers"], {"p": provider})

    def test_update_provider(self):
        self.reply((204, None))
        self.api.update_provider("订阅 / A")
        self.assertEqual(self.conn.request.call_args.args[:3],
                         ("PUT", "/providers/proxies/" + quote("订阅 / A", safe=""), None))

    def test_update_providers_continues_after_error(self):
        api, commands, events = Mock(), Queue(), Queue()
        api.update_provider.side_effect = [Error("HTTP 500"), None]
        update_providers(api, ("甲", "乙"), commands, events)
        self.assertEqual(api.update_provider.call_args_list, [call("甲"), call("乙")])
        self.assertIn("1/2", events.get_nowait()[1])
        self.assertIn("2/2", events.get_nowait()[1])
        action, summary = commands.get_nowait()
        self.assertEqual(action, "updated")
        self.assertIn("甲 · HTTP 500", summary)

    def test_global_member_order_ignores_group_response_order_and_plain_nodes(self):
        groups = [
            {"name": "手动选择", "all": ["DIRECT"]},
            {"name": "GLOBAL", "all": ["DIRECT", "国外流量", "手动选择"]},
            {"name": "国外流量", "all": ["手动选择"]},
        ]
        for items in (groups, groups[::-1]):
            self.reply((200, {"mode": "rule"}), (200, {"proxies": items}), (200, {"providers": {}}))
            self.assertEqual(self.api.snapshot()["groups"], ["国外流量", "手动选择", "GLOBAL"])
            self.assertEqual(self.conn.request.call_args_list[-2].args[:2], ("GET", "/group"))

    def test_group_required(self):
        self.reply((200, {"mode": "rule"}), (404, {}))
        with self.assertRaisesRegex(Error, "/group"):
            self.api.snapshot()
        self.assertEqual(self.conn.request.call_count, 2)

    def test_delay(self):
        self.reply((200, {"delay": 52}))
        self.assertEqual(self.api.delay("a/b"), 52)
        self.assertIn("/proxies/a%2Fb/delay?timeout=5000", self.conn.request.call_args.args[1])

    def test_provider_delay_uses_healthcheck_directly(self):
        self.reply((200, {"delay": 152}))
        self.assertEqual(self.api.delay("香港 / 1", provider="订阅 A/B"), 152)
        self.assertEqual(self.conn.request.call_count, 1)
        method, path = self.conn.request.call_args.args[:2]
        self.assertEqual(method, "GET")
        self.assertEqual(path.split("?")[0],
                         f"/providers/proxies/{quote('订阅 A/B', safe='')}/{quote('香港 / 1', safe='')}/healthcheck")
        self.assertIn("timeout=5000", path)
        self.assertIn("url=", path)

    def test_auth_error_and_redirect(self):
        self.reply((401, {}), (302, {}))
        for _ in range(2):
            with self.assertRaises(Error) as error:
                self.api.snapshot()
            self.assertNotIn("test-secret", str(error.exception))
        self.assertEqual(self.conn.request.call_count, 2)

    def test_override_does_not_reuse_key(self):
        with tempfile.TemporaryDirectory() as folder, patch.dict(os.environ, {"XDG_CONFIG_HOME": folder}, clear=True):
            path = Path(folder) / "q-clash/config.json"
            path.parent.mkdir()
            path.write_text('{"secret":"local"}')
            self.assertEqual(Controller.load().headers["Authorization"], "Bearer local")
            os.environ["CLASH_SERVER"] = "http://localhost:9090"
            self.assertEqual(Controller.load().headers, {})
            os.environ["CLASH_SECRET"] = "override"
            self.assertEqual(Controller.load().headers["Authorization"], "Bearer override")


class InteractionTests(unittest.TestCase):
    def setUp(self):
        self.jobs = Queue()
        self.state = State(self.jobs)
        self.nodes = ["直连", "美国 / 01", "香港", "新加坡", "日本", "A", "B", "C", "D"]
        self.snapshot = {
            "groups": ["自动", "手动"], "mode": "rule", "warning": "",
            "providers": {"甲": {"proxies": []}, "乙": {"proxies": [{"name": "香港"}]}},
            "proxies": {
                **{name: {"type": "Shadowsocks"} for name in self.nodes},
                "自动": {"all": self.nodes, "now": "香港", "type": "URLTest"},
                "手动": {"all": self.nodes, "now": "直连", "type": "Selector"},
                "香港": {"type": "SS", "history": [{"delay": 50}]},
            },
        }
        self.state.update("snapshot", self.snapshot)
        self.screen = Mock()
        self.screen.getmaxyx.return_value = (14, 80)
        with patch("curses.has_colors", return_value=False):
            self.view = View(self.screen, "http://router:9090", self.state)
        self.view.draw()

    def click(self, x, y, flag=curses.BUTTON1_PRESSED):
        self.view.mouse(x, y, flag)
        self.view.draw()

    def press(self, *keys):
        for key in keys:
            self.state.key(key, self.view.page)
        self.view.draw()

    @patch.dict(os.environ, {"NO_COLOR": "1"})
    def test_no_color_keeps_cursor_and_active_node_distinct(self):
        with patch("curses.has_colors", return_value=True), patch("curses.use_default_colors"), patch("curses.init_pair") as init_pair:
            self.view.styles = palette()
            init_pair.assert_not_called()
        self.screen.reset_mock()
        self.press("l", "j")
        markers = [(y, text) for (y, _, text, _), _kwargs in self.screen.addstr.call_args_list
                   if text in ("▌", "●") and y >= 4]
        self.assertEqual(markers, [(4, "●"), (5, "▌")])

    def test_double_click_applies_once(self):
        self.click(6, 5)
        self.assertEqual(self.state.group, "手动")
        self.click(45, 6)
        self.click(45, 6, curses.BUTTON1_RELEASED)
        self.assertTrue(self.jobs.empty())
        self.assertEqual(self.state.node, "美国 / 01")
        self.click(45, 6)
        self.click(45, 6, curses.BUTTON1_RELEASED)
        self.assertEqual(self.jobs.get_nowait(), ("select", "手动", "美国 / 01"))
        self.assertTrue(self.jobs.empty())

    def test_auto_group_never_written(self):
        self.click(40, 5)
        self.click(40, 5)
        self.press("\n")
        self.assertTrue(self.jobs.empty())

    def test_scroll_tabs_and_mode(self):
        self.click(50, 5)
        self.click(50, 5, curses.BUTTON4_PRESSED)
        self.assertEqual(self.state.node, "香港")
        self.click(22, 0)
        self.assertEqual(self.state.focus, "connections")
        self.click(12, 0)
        self.assertEqual(self.state.focus, "groups")
        self.click(72, 0)
        self.assertEqual(self.state.popup, "mode")
        self.click(40, 6)
        self.assertEqual(self.jobs.get_nowait(), ("mode", "global"))

    def test_tab_cycles_pages_from_either_column(self):
        self.press("l", "\t")
        self.assertEqual(self.state.focus, "connections")
        self.press("\t")
        self.assertEqual(self.state.focus, "providers")
        self.press("\t")
        self.assertEqual(self.state.focus, "groups")
        self.press("l", curses.KEY_BTAB)
        self.assertEqual(self.state.focus, "providers")
        self.press("/", "甲", curses.KEY_BTAB)
        self.assertEqual(self.state.focus, "connections")
        self.assertFalse(self.state.searching)
        self.assertFalse(self.state.filter)
        self.press(curses.KEY_BTAB)
        self.assertEqual(self.state.focus, "groups")
        self.assertTrue(self.jobs.empty())

    def test_uppercase_h_l_cycle_tabs_except_during_search(self):
        self.press("l")
        self.assertEqual(self.state.focus, "nodes")
        self.press("H")
        self.assertEqual(self.state.focus, "providers")
        self.press("L")
        self.assertEqual(self.state.focus, "groups")
        self.press("l", "L")
        self.assertEqual(self.state.focus, "connections")
        self.press("/", "H", "L")
        self.assertEqual(self.state.focus, "connections")
        self.assertEqual(self.state.filter, "HL")

    def test_provider_mouse_update_and_refresh(self):
        self.click(32, 0)
        self.assertEqual(self.state.focus, "providers")
        self.click(5, 6)
        self.assertEqual(self.state.provider, "乙")
        self.assertTrue(self.jobs.empty())
        self.click(73, 5)
        self.assertEqual(self.jobs.get_nowait(), ("update", ("甲",)))
        self.state.update("updating", "更新订阅 1/1 · 甲")
        self.press("U")
        self.assertTrue(self.jobs.empty())
        self.state.update("done", "订阅已更新")
        self.state.update("snapshot", self.snapshot)
        self.assertEqual(self.state.provider, "甲")
        self.click(30, 13)
        self.assertEqual(self.jobs.get_nowait(), ("update", ("甲", "乙")))

    def test_provider_keyboard_and_filter(self):
        self.press("3", "j", "u")
        self.assertEqual(self.jobs.get_nowait(), ("update", ("乙",)))
        self.state.update("done", "")
        self.press("/", "甲", "\n", "U")
        self.assertEqual(self.jobs.get_nowait(), ("update", ("甲", "乙")))
        self.state.update("done", "")
        self.state.update("snapshot", dict(self.snapshot, providers={}))
        self.press("u", "U", "t", "\n")
        self.assertTrue(self.jobs.empty())

    def test_default_delay_order_across_groups(self):
        self.state.update("delay", {"直连": 0, "新加坡": 20, "日本": 50, "A": 90})
        expected = ["新加坡", "香港", "日本", "A", "直连", "美国 / 01", "B", "C", "D"]
        self.assertEqual(self.state.rows("groups"), ["自动", "手动"])
        self.assertEqual(self.state.rows("nodes"), expected)
        self.assertEqual(self.state.node, "香港")
        self.press("j")
        self.assertEqual(self.state.rows("nodes"), expected)
        self.assertEqual(self.state.node, "直连")
        self.state.update("delay", {"直连": 10})
        self.assertEqual(self.state.rows("nodes")[0], "直连")
        self.assertEqual(self.state.node, "直连")

    def test_udp_keeps_pass_before_direct(self):
        self.state.current.update(all=["PASS", "DIRECT"], now="PASS")
        self.state.proxies.update(PASS={"type": "Pass"}, DIRECT={"type": "Direct"})
        self.state.update("delay", {"DIRECT": 46})
        self.assertEqual(self.state.rows("nodes"), ["PASS", "DIRECT"])
        self.state.update("delay", {"DIRECT": 1, "PASS": 0})
        self.assertEqual(self.state.rows("nodes"), ["PASS", "DIRECT"])

    def test_delay_sort_only_reorders_proxy_slots(self):
        original = ["美国 / 01", "手动", "香港", "REJECT", "日本"]
        self.state.current["all"] = original
        self.state.proxies["REJECT"] = {"type": "Reject"}
        self.state.update("delay", {"美国 / 01": 99, "手动": 1, "REJECT": 2, "日本": 12})
        self.assertEqual(self.state.rows("nodes"), ["日本", "手动", "香港", "REJECT", "美国 / 01"])
        self.press("s")
        self.assertEqual(self.state.rows("nodes"), original)

    def test_search_sort_and_refresh(self):
        self.press("j", "l", "/", "美", "\n")
        self.assertEqual(self.state.rows("nodes"), ["美国 / 01"])
        self.press("\x1b", "s")
        self.assertEqual(self.state.rows("nodes"), self.nodes)
        self.press("s")
        self.assertEqual(self.state.rows("nodes")[0], "香港")
        self.state.update("snapshot", self.snapshot)
        self.press("\n")
        self.assertEqual(self.jobs.get_nowait(), ("select", "手动", "美国 / 01"))

    def test_click_toolbar_and_cancel_mode(self):
        self.click(72, 0)
        self.click(1, 2)
        self.assertIsNone(self.state.popup)
        self.click(21, 13)
        self.assertEqual(self.jobs.get_nowait(), ("group_delay", dict.fromkeys(self.nodes)))

    def test_delay_follows_focused_panel(self):
        self.press("j", "t")
        self.assertEqual(self.jobs.get_nowait(), ("group_delay", dict.fromkeys(self.nodes)))
        self.state.update("delay", dict.fromkeys(self.nodes, 50))
        self.view.draw()
        self.click(45, 4)
        self.click(21, 13)
        self.assertEqual(self.jobs.get_nowait(), ("delay", "直连", None))
        self.state.update("done", "")
        self.click(6, 5)
        self.click(21, 13)
        self.assertEqual(self.jobs.get_nowait(), ("group_delay", dict.fromkeys(self.nodes)))

    def test_provider_delay_by_keyboard_and_mouse(self):
        self.state.proxies["香港"]["provider-name"] = "订阅"
        self.press("l", "t")
        self.assertEqual(self.jobs.get_nowait(), ("delay", "香港", "订阅"))
        self.state.update("done", "")
        self.click(21, 13)
        self.assertEqual(self.jobs.get_nowait(), ("delay", "香港", "订阅"))
        self.state.update("done", "")
        self.press("T")
        self.assertEqual(self.jobs.get_nowait(), ("group_delay", dict.fromkeys(self.nodes) | {"香港": "订阅"}))

    def test_group_prioritizes_previous_delays_even_with_sorting_off_and_filter(self):
        self.state.current["now"] = "直连"
        self.state.update("delay", {"直连": 0, "美国 / 01": None, "日本": 50, "D": 12, "A": 90})
        self.press("s", "l", "/", "香", "\n", "T")
        _, targets = self.jobs.get_nowait()
        self.assertEqual(list(targets), ["直连", "D", "香港", "日本", "A", "美国 / 01", "新加坡", "B", "C"])
        self.assertEqual(self.state.rows("nodes"), ["香港"])

        self.state.update("delay", dict.fromkeys(targets, 80) | {"B": 10, "D": 0})
        self.state.current["now"] = "日本"
        self.press("T")
        _, targets = self.jobs.get_nowait()
        self.assertEqual(list(targets), ["日本", "B", "直连", "美国 / 01", "香港", "新加坡", "A", "C", "D"])

    @patch("q_clash.app.DELAY_WORKERS", 2)
    def test_group_streams_results_while_first_node_is_blocked(self):
        started, release = Event(), Event()
        events = Queue()
        api = Mock()

        def delay(name, provider):
            if name == "直连":
                started.set()
                release.wait(5)
                return 72
            if name == "香港":
                raise Error("请求超时")
            return 12

        api.delay.side_effect = delay
        self.state.current["all"] = ["直连", "新加坡", "香港"]
        self.state.current["now"] = "直连"
        self.state.proxies["新加坡"]["provider-name"] = "订阅"
        self.state.update("delay", {"直连": 20, "新加坡": 40})
        self.press("l", "/", "香", "\n", "T", "T")
        command, targets = self.jobs.get_nowait()
        self.assertEqual(command, "group_delay")
        self.assertTrue(self.jobs.empty())
        self.press("\x1b")
        try:
            start_group_delay(api, targets, events)
            self.assertTrue(started.wait(2))
            self.state.update(*events.get(timeout=2))
            self.assertEqual(self.state.delay("新加坡"), 12)
            self.assertEqual(self.state.rows("nodes")[0], "新加坡")
            self.assertEqual(self.state.node, "香港")
            self.assertIn("1/3", self.state.progress)
            api.delay.assert_any_call("新加坡", "订阅")
            self.state.update(*events.get(timeout=2))
            self.assertIsNone(self.state.delay("香港"))
            self.assertEqual(self.state.pending, {"直连"})
            self.press("h", "j")
            self.assertIn("自动", self.state.progress)
        finally:
            release.set()
        self.state.update(*events.get(timeout=2))
        self.assertFalse(self.state.pending)
        self.assertEqual(self.state.delay("直连"), 72)
        self.assertEqual(self.state.group, "手动")
        self.assertIn("1 个失败", self.state.message)
        self.assertEqual(api.delay.call_count, 3)

    def test_stats_reset_and_search(self):
        conn = {"id": "abc", "metadata": {"host": "example.org"}, "chains": ["香港"]}
        self.state.update("stats", (1, {"downloadTotal": 300}))
        self.state.update("stats", (3, {"downloadTotal": 100, "uploadTotal": 42, "connections": [conn]}))
        self.assertEqual(self.state.rates[-1], (0, 21))
        self.press("2", "/", "香", "\n")
        self.assertEqual(self.state.connection, "abc")
        self.state.update("stats_error", "offline")
        self.assertIsNone(self.state.connection)
        self.assertFalse(self.state.rates)

    def test_resize_and_wide_characters(self):
        self.assertEqual(fit("中文abc", 4), "中… ")
        self.assertEqual(fit("A\nB", 3), "A B")
        for size in [(12, 40), (14, 64), (40, 120)]:
            self.screen.getmaxyx.return_value = size
            self.view.draw()
            self.assertEqual(self.view.small, size[0] < 14)
