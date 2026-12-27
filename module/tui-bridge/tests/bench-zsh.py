"""Measure Zsh prompt and highlighting latency in private PTYs. Run in a Git checkout of these dotfiles."""
import argparse
import fcntl
import json
import os
import pty
import random
import re
import select
import shutil
import signal
import socket
import statistics
import struct
import sys
import tempfile
import termios
import time
from collections import defaultdict
from pathlib import Path

READY = b'\x1b[?2004h'
GIT = b'@RTG@'
PAINT = b'@RTH@'
ANSI = re.compile(rb'\x1b\][^\a]*\a|\x1b\[[0-9;?=<> :]*[a-zA-Z~]|\x1b[=>]')
CONFIG = r'''
OSTYPE=linux-gnu  # Select the private XDG test socket.
source "$HOME/.dotfiles/zshrc"
fc -p
unset HISTFILE
SAVEHIST=0
[[ $_tui_enabled == 1 && -n $_tui_fd ]] || exit 1
functions[_tui_apply]=${functions[_tui_apply]/'zle -R'/'zle -R; print -rn -- "@RTH@"'}
functions[_tui_status]+=$'\n[[ -n $_prompt_git ]] && print -rn -- "@RTG@"'
'''


def exchange(fd, duration, markers=(), send=b''):
    data = b''
    found = {}
    start = time.perf_counter()
    if send:
        os.write(fd, send)
    while (left := duration - (time.perf_counter() - start)) > 0:
        if not select.select([fd], [], [], left)[0]:
            break
        chunk = os.read(fd, 32768)
        if not chunk:
            raise RuntimeError("Zsh exited")
        data += chunk
        elapsed = (time.perf_counter() - start) * 1000
        for key in markers:
            if key in (ANSI.sub(b'', data) if len(key) == 1 else data):
                found.setdefault(key, elapsed)
        if markers and len(found) == len(markers):
            break
    if len(found) != len(markers):
        raise TimeoutError(f"missing markers {set(markers) - found.keys()}")
    return found


def stats(addr):
    with socket.socket(socket.AF_UNIX) as client:
        client.settimeout(3)
        client.connect(addr)
        client.sendall(b'S\x1f\x1e')
        data = b''
        while not data.endswith(b'\x1e'):
            chunk = client.recv(4096)
            if not chunk:
                raise RuntimeError("stats unavailable")
            data += chunk
        return json.loads(data[:-1])


def sample(root, addr, results, count):
    pid, fd = pty.fork()
    if not pid:
        os.chdir(Path.home() / '.dotfiles')
        fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack('HHHH', 36, 160, 0, 0))
        os.environ.update(TERM='xterm-256color', ZDOTDIR=str(root), XDG_RUNTIME_DIR=str(Path(addr).parent.parent),
                          GIT_OPTIONAL_LOCKS='0')
        os.execvp('zsh', ['zsh', '-i'])
    try:
        exchange(fd, 10, [READY, GIT])
        exchange(fd, 2.1)
        rng = random.Random(123)
        for i in range(count + 3):
            exchange(fd, 3, [b':', PAINT], b':')
            exchange(fd, .028)
            if i == 3:
                before = stats(addr)
            times = exchange(fd, 4, [READY, GIT], b'\r')
            if i >= 3:
                results['prompt'].append(times[READY])
                results['git'].append(times[GIT])
            exchange(fd, rng.uniform(.034, .064))
        after = stats(addr)
        git = after['git']['requests'] - before['git']['requests']
        names = after['metadata']['requests'] - before['metadata']['requests']
        print(f'G={git} N={names}', flush=True)
        if git != count or names != count:
            raise RuntimeError('unexpected query counts')
        for cmd in (b'git status', b'ls -lah', b'nix flake show', b'docker ps -a'):
            for ch in cmd:
                exchange(fd, rng.uniform(.050, .079))
                if termios.tcgetattr(fd)[3] & termios.ECHO:
                    raise RuntimeError('ZLE not active')
                key = bytes([ch])
                times = exchange(fd, 2, [key, PAINT], key)
                results['echo'].append(times[key])
                results['highlight'].append(times[PAINT])
            exchange(fd, .09, send=b'\x15')
    finally:
        os.close(fd)
        os.waitpid(pid, 0)


def run(root, args):
    (root / '.zshrc').write_text(CONFIG)
    for cache in Path.home().glob('.zcompdump*'):
        if cache.is_file():
            shutil.copy2(cache, root / cache.name)
    runtime = root / '.local/state' if sys.platform == 'darwin' else root
    addr = str(runtime / 'tui-bridge/socket')
    env = dict(os.environ, HOME=str(root), XDG_RUNTIME_DIR=str(root))
    pid = os.posix_spawnp('tui-bridge', ['tui-bridge', '--serve-local'], env)
    results = defaultdict(list)
    try:
        deadline = time.monotonic() + 3
        while not Path(addr).is_socket():
            if time.monotonic() >= deadline:
                raise RuntimeError('private Zsh socket unavailable')
            time.sleep(.01)
        for _ in range(args.rounds):
            sample(root, addr, results, args.count)
    finally:
        os.kill(pid, signal.SIGTERM)
        os.waitpid(pid, 0)
    print('metric samples median_ms p95_ms')
    for name, values in results.items():
        p95 = sorted(values)[round(.95 * (len(values) - 1))]
        print(name, len(values), round(statistics.median(values), 3), round(p95, 3))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--rounds', type=int, default=3)
    parser.add_argument('--count', type=int, default=21)
    args = parser.parse_args()
    if min(args.rounds, args.count) < 1:
        parser.error('rounds and count must be positive')
    with tempfile.TemporaryDirectory(prefix='tui-zsh-') as temp:
        run(Path(temp), args)
