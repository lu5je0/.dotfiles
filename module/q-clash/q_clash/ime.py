"""Send the same tui-bridge OSC messages as Neovim and zsh."""

import base64
import curses
import json
import os
import signal
import sys
from contextlib import contextmanager, suppress


def send_ime(method):
    payload = {"id": 1, "module": "ime", "method": method, "params": {}}
    encoded = base64.b64encode(json.dumps(payload, separators=(",", ":")).encode())
    osc = b"\x1b]1337;SetUserVar=tui-bridge=" + encoded + b"\x07"
    if os.getenv("TMUX"):
        osc = b"\x1bPtmux;" + osc.replace(b"\x1b", b"\x1b\x1b") + b"\x1b\\"
    with suppress(OSError):
        os.write(sys.stdout.fileno(), osc)


@contextmanager
def disable_ime(screen):
    def terminate(signum, _frame):
        raise SystemExit(128 + signum)

    def suspend(_signum, _frame):
        send_ime("insert")
        curses.endwin()
        os.kill(os.getpid(), signal.SIGSTOP)
        curses.reset_prog_mode()
        screen.refresh()
        send_ime("normal")

    handlers = {}
    try:
        for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT):
            handlers[sig] = signal.signal(sig, terminate)
        handlers[signal.SIGTSTP] = signal.signal(signal.SIGTSTP, suspend)
        send_ime("normal")
        yield
    finally:
        send_ime("insert")
        for sig, previous in handlers.items():
            signal.signal(sig, previous)
