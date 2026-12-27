"""Unix integration test: python3 tests/test-server.py /path/to/tui-bridge."""

import json
import os
import select
import signal
import socket
import subprocess
import sys
import tempfile
import time
from contextlib import contextmanager, suppress
from pathlib import Path


@contextmanager
def server(binary, root, env):
    address = str(root / "socket")
    if sys.platform == "darwin":
        with local_server(binary, address, env) as pid:
            yield address, pid
        return
    # Model systemd's Accept=no socket activation. Only the child gets fd 3.
    with socket.socket(socket.AF_UNIX) as listener:
        listener.bind(address)
        listener.listen()
        pid = os.posix_spawn(binary, [binary, "--serve"], env, file_actions=[
            (os.POSIX_SPAWN_DUP2, listener.fileno(), 3),
        ])
    try:
        yield address, pid
    finally:
        os.kill(pid, signal.SIGKILL)
        os.waitpid(pid, 0)


def client(address):
    sock = socket.socket(socket.AF_UNIX)
    sock.settimeout(5)
    sock.connect(address)
    return sock


def frame(*fields):
    return ("\x1f".join(map(str, fields)) + "\x1e").encode()


def read(sock, end=b"\x1e"):
    # These replies are tiny. Leave the next frame in the socket so select()
    # also detects duplicate replies sent to the wrong client.
    data = bytearray()
    while (byte := sock.recv(1)) != end:
        assert byte, f"unexpected EOF after {data!r}"
        data += byte
    return data.decode()


def check_shell(sock, repo, color, style, counts):
    # Git queries and highlighting run on separate workers, in either order.
    replies = {}
    for _ in range(2):
        tag, *fields = read(sock).split("\x1f")
        replies[tag] = fields
    assert replies["H1"] == [f"0 2 {color}", f"3 9 {style}"], replies
    git = replies["G1"]
    assert git[:4] == ["1", str(repo), "", repo.name], git
    assert git[9:13] == counts, git


def check_error(sock, request_id, code):
    reply = json.loads(read(sock, b"\n"))
    assert reply["id"] == request_id and reply["ok"] is False, reply
    assert reply["error"]["code"] == code, reply


def shell_threads(pid):
    threads = {}
    if sys.platform != "linux":
        return threads
    for task in Path(f"/proc/{pid}/task").iterdir():
        # Threads may exit between listing the directory and reading comm.
        with suppress(FileNotFoundError, ProcessLookupError):
            name = (task / "comm").read_text().strip()
            if name in {"tui-git", "tui-scan", "tui-highlight"}:
                threads[task.name] = name
    return threads


def stats(address):
    with client(address) as probe:
        probe.sendall(frame("S", ""))
        return json.loads(read(probe))


def exercise_stats(binary, address, pid, env, repo):
    # Looking at statistics must not count as a Zsh or start workers.
    baseline = stats(address)
    assert baseline["pid"] == pid
    assert baseline["clients"] == {"zsh": 0, "json": 0}
    assert baseline["metadata"] == {"entries": 0, "requests": 0, "hits": 0}
    assert not shell_threads(pid)
    cli = subprocess.check_output([binary, "stats", "--json"], env=env, timeout=5)
    assert json.loads(cli)["git"]["requests"] == 0
    assert b"Metadata" in subprocess.check_output([binary, "stats"], env=env, timeout=5)
    assert not shell_threads(pid)

    sub = repo / "subdir"
    sub.mkdir()
    with client(address) as a, client(address) as b:
        for sock, name in [(a, "first"), (b, "second"), (a, "first")]:
            sock.sendall(frame("N", name) + frame("H1", name))
            assert read(sock) == f"H1\x1f0 {len(name)} fg=green"
        # Send several requests together. Verify request tags even when the
        # client is reusing its peer's sequence numbers in a different folder.
        for sock, folder in [(a, repo), (b, sub)]:
            sock.sendall(b"".join(frame(f"G{i}", folder) for i in range(16)))
        for sock in [a, b]:
            for i in range(16):
                fields = read(sock).split("\x1f")
                assert fields[:3] == [f"G{i}", "1", str(repo)], fields
                assert fields[10:14] == ["1", "1", "0", "1"], fields
        report = stats(address)
        assert report["clients"]["zsh"] == 2
        assert report["metadata"] == {"entries": 2, "requests": 3, "hits": 1}
        assert report["repositories"]["entries"] == 1
        assert report["highlight"]["completed"] == 3
        git = report["git"]
        assert git["requests"] == git["completed"] == 32
        assert git["merged"] > 0 and git["scans"] + git["merged"] == 32
        assert git["max_us"] >= git["mean_us"] > 0
        assert "first" not in str(report) and str(repo) not in str(report)

        # A command that just changed the tree must never see a cached result.
        (repo / "untracked").unlink()
        b.sendall(frame("G9", sub))
        assert read(b).split("\x1f")[13] == "0"
        (repo / "untracked").touch()
        a.sendall(frame("G9", repo))
        assert read(a).split("\x1f")[13] == "1"
        assert stats(address)["git"]["scans"] == git["scans"] + 2

    # Even a single shell can reuse a cached N frame after preexec disconnects it.
    with client(address) as c:
        c.sendall(frame("N", "first") + frame("H1", "first"))
        assert read(c) == "H1\x1f0 5 fg=green"
        assert stats(address)["metadata"]["hits"] == 2


def exercise_scan(address, root, env):
    repo = root / "scan"
    repo.mkdir()

    def git(*args):
        subprocess.run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.org",
                        *args], cwd=repo, env=env, check=True, stdout=subprocess.DEVNULL)

    git("init", "-q", "-b", "main")
    # Cross several directory splits and staged scan shards.
    for i in range(64):
        folder = repo / str(i)
        folder.mkdir()
        for j in range(10):
            (folder / str(j)).write_text("clean\n")
    git("add", ".")
    git("commit", "-qm", "base")
    git("remote", "add", "origin", str(repo))
    git("update-ref", "refs/remotes/origin/main", "HEAD")
    git("branch", "--set-upstream-to=origin/main")
    git("config", "branch.main.pushRemote", "origin")

    with client(address) as sock:
        def check(counts, divergence):
            sock.sendall(frame("G7", repo))
            fields = read(sock).split("\x1f")
            assert fields[1:3] == ["1", str(repo)] and fields[4:7] == ["main", "main", "origin"]
            assert list(map(int, fields[10:14])) == counts, fields
            assert list(map(int, fields[14:16])) == divergence, fields
            assert fields[21] == "origin" and list(map(int, fields[23:25])) == divergence, fields

        clean = [0, 0, 0, 0]
        check(clean, [0, 0])
        # In-place writes change file contents without changing directory mtimes.
        for i in (0, 31, 63):
            (repo / str(i) / "0").write_text("changed\n")
        check([0, 3, 0, 0], [0, 0])
        git("add", ".")
        check([3, 0, 0, 0], [0, 0])
        git("commit", "-qm", "advance")
        check(clean, [1, 0])
        git("update-ref", "refs/remotes/origin/main", "HEAD")
        check(clean, [0, 0])
        git("update-ref", "refs/heads/main", "HEAD^")
        check([3, 0, 0, 0], [0, 1])


def exercise(address, pid, left, right):
    with client(address) as a, client(address) as b, client(address) as n1, client(address) as n2:
        # Split a UTF-8 command in the middle of a character. Keep both partial
        # requests open while the other clients get their complete responses.
        query = frame("H1", "函数 staged")
        a.sendall(frame("C", left, left) + frame("N", "函数", "ll") + frame("G1", left) + query[:4])
        b.sendall(frame("C", right, right) + frame("N", "rr") + frame("G1", right) + query)
        unknown = b'{"id":1,"module":"unknown","method":"test","params":{}}\n'
        n1.sendall(unknown[:1])
        n2.sendall(b'{"id":1}\n')
        check_shell(b, right, "fg=red,bold", "none", ["0", "0", "0", "0"])
        check_error(n2, 1, "INVALID_REQUEST")

        a.sendall(query[4:])
        n1.sendall(unknown[1:] + b'{"id":2}\n')
        n2.sendall(unknown)
        check_shell(a, left, "fg=green", "underline", ["1", "1", "0", "1"])
        check_error(n1, 1, "INVALID_MODULE")
        check_error(n1, 2, "INVALID_REQUEST")
        check_error(n2, 1, "INVALID_MODULE")

        # N replaces the names on one connection only.
        a.sendall(frame("N", "zz") + frame("H2", "ll") + frame("H3", "rr"))
        b.sendall(frame("H2", "rr"))
        assert read(a) == "H2\x1f0 2 fg=red,bold"
        assert read(a) == "H3\x1f0 2 fg=red,bold"
        assert read(b) == "H2\x1f0 2 fg=green"
        assert not select.select([a, b, n1, n2], [], [], 0)[0]
        workers = shell_threads(pid)
        if sys.platform == "linux":
            assert set(workers.values()) == {"tui-git", "tui-scan", "tui-highlight"}, workers

        # Metadata belongs to the connection. Alias hints never carry a body.
        a.sendall(frame("N", "git", "\x1dsudo\x1ds", "\x1dmissing\x1dgone") +
                  frame("H4", "s -u root git") + frame("H5", "gone"))
        b.sendall(frame("N", "git", "s", "\x1dno-comments", "\x1dno-autocd") +
                  frame("H4", "s git") + frame("H5", "s # hi"))
        assert read(a) == "H4\x1f0 1 fg=green\x1f2 4 none\x1f5 9 none\x1f10 13 fg=green"
        assert read(a) == "H5\x1f0 4 fg=red,bold"
        assert read(b) == "H4\x1f0 1 fg=green\x1f2 5 none"
        assert read(b) == "H5\x1f0 1 fg=green\x1f2 3 none\x1f4 6 none"
        a.sendall(frame("H6", "git stag") + frame("H7", "git stag ") + frame("H8", "./"))
        b.sendall(frame("H6", "git stag") + frame("H8", "./"))
        assert read(a) == "H6\x1f0 3 fg=green\x1f4 8 underline"
        assert read(a) == "H7\x1f0 3 fg=green\x1f4 8 none"
        assert read(a) == "H8\x1f0 2 fg=green,underline"
        assert read(b) == "H6\x1f0 3 fg=green\x1f4 8 none"
        assert read(b) == "H8\x1f0 2 fg=red,bold"

        # Close with pending work. A fresh client must not inherit replies or aliases.
        a.sendall(frame("G9", right))
        a.close()
        n1.sendall(unknown)
        n1.close()
        with client(address) as fresh:
            fresh.sendall(frame("C", right, right) + frame("H1", "zz"))
            assert read(fresh) == "H1\x1f0 2 fg=red,bold"
            b.sendall(frame("G2", left))
            status = read(b)
            assert status.split("\x1f")[:5] == ["G2", "1", str(left), "", left.name]
            n2.sendall(unknown)
            check_error(n2, 1, "INVALID_MODULE")
            assert not select.select([fresh, b, n2], [], [], 0)[0]

        # The remaining shell keeps its workers alive past the shutdown delay.
        assert not select.select([b, n2], [], [], 2.2)[0]
        assert shell_threads(pid).keys() == workers.keys()
        b.close()

        # A JSON client alone must not keep the shell workers alive.
        deadline = time.monotonic() + 5
        # Repeated stats queries must not postpone the idle deadline.
        while True:
            idle = stats(address)
            if not shell_threads(pid) and not idle["metadata"]["entries"] and not idle["repositories"]["entries"]:
                break
            assert time.monotonic() < deadline, f"shell still active: {idle}"
            time.sleep(0.05)
        assert idle["metadata"]["entries"] == idle["repositories"]["entries"] == 0
        assert idle["clients"] == {"zsh": 0, "json": 1}
        assert idle["desktop"]["completed"] > 0
        n2.sendall(unknown)
        check_error(n2, 1, "INVALID_MODULE")
        with client(address) as shell:
            shell.sendall(frame("G2", left))
            assert read(shell) == status
            if sys.platform == "linux":
                assert "tui-git" in shell_threads(pid).values()


@contextmanager
def local_server(binary, address, env):
    process = subprocess.Popen([binary, "--serve-local"], env=env)
    try:
        deadline = time.monotonic() + 5
        while True:
            assert process.poll() is None
            try:
                assert stats(address)["pid"] == process.pid
                break
            except (ConnectionRefusedError, FileNotFoundError):
                assert time.monotonic() < deadline
                time.sleep(0.01)
        yield process.pid
    finally:
        process.kill()
        process.wait()


def exercise_local(binary, sockdir, env):
    address = str(sockdir / "socket")
    # Reclaim a stale socket, then reject a second owner.
    with local_server(binary, address, env) as pid:
        assert (sockdir / "socket").stat().st_mode & 0o777 == 0o600
        assert subprocess.run([binary, "--serve-local"], env=env, timeout=3).returncode != 0
        assert stats(address)["pid"] == pid
    if "--unmanaged" in sys.argv:
        # Each launcher has already exited before the next connection.
        launchers = [subprocess.Popen([binary, "--ensure"], env=env, start_new_session=True)
                     for _ in range(8)]
        codes = [p.wait(timeout=5) for p in launchers]
        pid = stats(address)["pid"]
        try:
            assert codes == [0] * len(launchers), codes
            with client(address) as shell:
                shell.sendall(frame("H1", "absent"))
                assert read(shell).startswith("H1")
            time.sleep(2.3)
            subprocess.run([binary, "--ensure"], env=env, timeout=3, check=True)
            assert stats(address)["pid"] == pid
        finally:
            os.kill(pid, signal.SIGTERM)
        print("PASS concurrent detached launch, idle survival and reconnection")
    print("PASS private listener, stale socket recovery and single ownership")


def main(binary):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp).resolve()
        env = dict(PATH=os.environ["PATH"], HOME=tmp, XDG_RUNTIME_DIR=tmp, GIT_CONFIG_NOSYSTEM="1")
        left, right = root / "left", root / "right"
        for repo in (left, right):
            subprocess.run(["git", "init", "-q", "-b", repo.name, repo], env=env, check=True)
        (left / "staged").write_text("staged\n")
        subprocess.run(["git", "add", "staged"], cwd=left, env=env, check=True)
        (left / "staged").write_text("modified after staging\n")
        (left / "untracked").touch()
        runtime = root / ".local/state" if sys.platform == "darwin" else root
        sockdir = runtime / "tui-bridge"
        sockdir.mkdir(mode=0o700, parents=True)
        with server(binary, sockdir, env) as (address, pid):
            exercise_stats(binary, address, pid, env, left)
            exercise(address, pid, left, right)
            exercise_scan(address, root, env)
        exercise_local(binary, sockdir, env)
        print("PASS multi-shard edits, staging and upstream/push divergence")
        print("PASS stats CLI, metadata reuse, Git merging, freshness and idle cleanup")
        print("PASS shared socket, Git status, highlighting, JSON routing, disconnects and Git restart")


if __name__ == "__main__":
    main(sys.argv[1])
