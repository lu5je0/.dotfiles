"""Set the terminal pane IME policy with OSC 57426."""

import curses
import os
import signal
import sys
from contextlib import contextmanager, suppress


def send_ime(setting):
    osc = b"\x1b]57426;pico;ime;" + setting + b"\x07"
    if os.getenv("TMUX"):
        osc = b"\x1bPtmux;" + osc.replace(b"\x1b", b"\x1b\x1b") + b"\x1b\\"
    with suppress(OSError):
        os.write(sys.stdout.fileno(), osc)


def release_ime():
    send_ime(b"enabled=1")
    send_ime(b"mode=en")


@contextmanager
def disable_ime(screen):
    def terminate(signum, _frame):
        raise SystemExit(128 + signum)

    def suspend(_signum, _frame):
        release_ime()
        curses.endwin()
        os.kill(os.getpid(), signal.SIGSTOP)
        curses.reset_prog_mode()
        screen.refresh()
        send_ime(b"enabled=0")

    handlers = {}
    try:
        for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT):
            handlers[sig] = signal.signal(sig, terminate)
        handlers[signal.SIGTSTP] = signal.signal(signal.SIGTSTP, suspend)
        send_ime(b"enabled=0")
        yield
    finally:
        release_ime()
        for sig, previous in handlers.items():
            signal.signal(sig, previous)
