import io
import os
import signal
import sys
import unittest
from pathlib import Path
from unittest.mock import Mock, call, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from q_clash import app, ui


NORMAL = b"\x1b]1337;SetUserVar=tui-bridge=eyJpZCI6MSwibW9kdWxlIjoiaW1lIiwibWV0aG9kIjoibm9ybWFsIiwicGFyYW1zIjp7fX0=\x07"
INSERT = b"\x1b]1337;SetUserVar=tui-bridge=eyJpZCI6MSwibW9kdWxlIjoiaW1lIiwibWV0aG9kIjoiaW5zZXJ0IiwicGFyYW1zIjp7fX0=\x07"


@patch.dict(os.environ, {"TMUX": ""})
@patch("q_clash.ime.sys.stdout", **{"fileno.return_value": 1})
@patch("q_clash.ime.os.write")
class IMETests(unittest.TestCase):
    def test_enter_and_exit(self, write, stdout):
        def running(*args):
            write.assert_called_once_with(1, NORMAL)

        with patch.object(ui, "event_loop", running):
            ui.run(Mock(), "", None, None)
        self.assertEqual(write.call_args_list, [call(1, NORMAL), call(1, INSERT)])

    def test_tmux_interrupt(self, write, stdout):
        os.environ["TMUX"] = "/tmp/tmux"
        with patch.object(ui, "event_loop", side_effect=KeyboardInterrupt), self.assertRaises(KeyboardInterrupt):
            ui.run(Mock(), "", None, None)
        self.assertEqual(write.call_args_list, [
            call(1, b"\x1bPtmux;\x1b" + osc + b"\x1b\\") for osc in (NORMAL, INSERT)
        ])

    def test_termination_restores_ime_and_handler(self, write, stdout):
        previous = signal.getsignal(signal.SIGTERM)

        def terminate(*args):
            signal.getsignal(signal.SIGTERM)(signal.SIGTERM, None)

        with patch.object(ui, "event_loop", terminate), self.assertRaises(SystemExit):
            ui.run(Mock(), "", None, None)
        self.assertEqual(write.call_args_list, [call(1, NORMAL), call(1, INSERT)])
        self.assertEqual(signal.getsignal(signal.SIGTERM), previous)

    def test_suspend_and_resume(self, write, stdout):
        def suspend(*args):
            signal.getsignal(signal.SIGTSTP)(signal.SIGTSTP, None)

        with (patch.object(ui, "event_loop", suspend), patch("q_clash.ime.os.kill") as stop,
              patch("curses.endwin"), patch("curses.reset_prog_mode")):
            ui.run(Mock(), "", None, None)
        stop.assert_called_once_with(os.getpid(), signal.SIGSTOP)
        self.assertEqual(write.call_args_list, [call(1, NORMAL), call(1, INSERT)] * 2)

    def test_status_without_osc(self, write, stdout):
        with patch.object(app.Controller, "load") as load, patch("sys.stdout", io.StringIO()):
            load.return_value.server = "http://router:9090"
            load.return_value.snapshot.return_value = {"groups": [], "mode": "rule"}
            self.assertEqual(app.main(["status"]), 0)
        write.assert_not_called()
