"""IME output stays on the interactive terminal and respects tmux passthrough."""
import os
import unittest
from unittest.mock import call, patch

from test_q_restic import q


OFF = b"\x1b]1337;SetUserVar=ime_enabled=MA==\x07"
ON = b"\x1b]1337;SetUserVar=ime_enabled=MQ==\x07"
ENGLISH = b"\x1b]1337;SetUserVar=ime_mode=ZW4=\x07"


@patch.dict(os.environ, {"TERM": "xterm-pico", "TMUX": "", "Q_RESTIC_IME_DEBUG": ""})
@patch.object(q.sys, "stdout", **{"fileno.return_value": 1})
@patch.object(q.os, "write")
class IMETests(unittest.TestCase):
    def test_release_only_once(self, write, stdout):
        gate = q.TerminalIMEGate()
        gate.disable()
        gate.restore()
        gate.restore()
        self.assertEqual(write.call_args_list, [call(1, osc) for osc in (OFF, ON, ENGLISH)])

    def test_tmux_suspend_resume(self, write, stdout):
        os.environ["TMUX"] = "/tmp/tmux"
        gate = q.TerminalIMEGate()
        gate.disable()
        with patch.object(q.signal, "signal"), patch.object(q.os, "kill"):
            gate._on_suspend(q.signal.SIGTSTP, None)
        gate.restore()
        self.assertEqual(write.call_args_list, [
            call(1, b"\x1bPtmux;\x1b" + osc + b"\x1b\\") for osc in (OFF, ON, ENGLISH) * 2
        ])

    def test_unknown_terminal(self, write, stdout):
        os.environ["TERM"] = "xterm-256color"
        gate = q.TerminalIMEGate()
        gate.disable()
        gate.restore()
        write.assert_not_called()
