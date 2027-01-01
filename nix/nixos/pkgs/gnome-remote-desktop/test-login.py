"""Run in a network-isolated Nix builder with a private PAM stack and D-Bus."""
import os
from pathlib import Path
import secrets
import socket
import subprocess
import threading
import time

os.environ["DBUS_SYSTEM_BUS_ADDRESS"] = os.environ["DBUS_SESSION_BUS_ADDRESS"]
helpers = Path(os.environ["GRD_HELPERS"])
processes = []
pam_workers = []


def start(*args, **env):
    process = subprocess.Popen(args, env={**os.environ, **env})
    processes.append(process)
    time.sleep(1)
    assert process.poll() is None, args


def serve_pam(listener):
    while True:
        conn, _ = listener.accept()
        with conn:
            worker = subprocess.Popen([helpers / "rdp-pam"], stdin=conn)
            pam_workers.append(worker)
            threading.Thread(target=worker.wait, daemon=True).start()


def connect(label, password, *, security="nla", pam=True, gdm=False, unlock=False, share=False):
    print("Testing", label, flush=True)
    for name in ("pam-called", "gdm", "unlock", "mutter", "redirect-mode"):
        Path(name).unlink(missing_ok=True)
    domain = ["/d:arch"] if Path("ios").exists() else []
    # Trust only this isolated builder's loopback endpoint with its ephemeral test secret.
    client = subprocess.Popen(
        ["xfreerdp", "/v:127.0.0.1:3389", "/u:lu5je0", *domain, "/from-stdin:force",
         "/cert:ignore", f"/sec:{security}", "/log-level:ERROR"], stdin=subprocess.PIPE
    )
    try:
        client.stdin.write(password + b"\n")
        client.stdin.close()
        for _ in range(100):
            if client.poll() is not None or Path("gdm").exists() or Path("mutter").exists():
                break
            time.sleep(0.1)
        time.sleep(0.3)
        if not share and not gdm:
            assert client.poll() is not None, "Expected client disconnect"
    finally:
        client.kill()
        client.wait(timeout=3)
    assert Path("pam-called").exists() == pam
    if share:
        mobile = any(Path(flag).exists() for flag in ("ios", "android", "unspecified"))
        expected_mode = "nla" if mobile else "rdstls"
        actual_mode = Path("redirect-mode").read_text()
        assert actual_mode == expected_mode, (label, actual_mode, expected_mode)
    for name, expected in (("gdm", gdm and "lu5je0"), ("unlock", unlock and "t42"),
                           ("mutter", share and "ready")):
        path = Path(name)
        actual = path.read_text() if path.exists() else False
        assert actual == expected, (label, name, actual, expected)


try:
    password = secrets.token_hex(16).encode()
    Path("current").write_bytes(password)
    sam = subprocess.run([helpers / "rdp-enroll"], input=password + b"\n",
                         stdout=subprocess.PIPE, check=True)
    Path("gnome-rdp.sam").write_bytes(sam.stdout)
    Path("gnome-rdp.sam").chmod(0o400)
    listener = socket.socket(socket.AF_UNIX)
    listener.bind("pam.sock")
    listener.listen(5)
    threading.Thread(target=serve_pam, args=(listener,), daemon=True).start()
    start("gjs", "test-login.js")
    start(os.environ["GRD"], "--system", "--rdp-port=3389",
          DBUS_SESSION_BUS_ADDRESS="unix:path=/nonexistent", CREDENTIALS_DIRECTORY=os.getcwd())
    connect("wrong NLA password", secrets.token_hex(16).encode(), pam=False)
    Path("current").write_bytes(secrets.token_hex(16).encode())
    connect("stale NLA verifier", password)
    connect("stale extended NLA verifier", password, security="ext")
    Path("current").write_bytes(password)
    connect("cold login", password, gdm=True)
    connect("extended NLA cold login", password, security="ext", gdm=True)
    Path("local-seat").touch()
    start(os.environ["GRD"], "--handover")
    Path("locked").touch()
    connect("locked local desktop", password, security="ext", unlock=True, share=True)
    connect("unlocked reconnect", password, share=True)
    Path("locked").touch()
    Path("ios").touch()
    Path("reject-redirect").touch()
    first_worker = len(pam_workers)
    connect("failed mobile redirect", password, security="ext")
    assert len(pam_workers) > first_worker
    for worker in pam_workers[first_worker:]:
        assert worker.wait(timeout=3) != 0
    assert Path("locked").exists()
    Path("reject-redirect").unlink()
    connect("mobile NLA handover", password, security="ext", unlock=True, share=True)
    connect("mobile reconnect", password, share=True)
    Path("locked").touch()
    Path("ios").unlink()
    Path("android").touch()
    connect("Android handover", password, unlock=True, share=True)
    Path("android").unlink()
    Path("unspecified").touch()
    Path("locked").touch()
    connect("iPad reporting OS 0", password, security="ext", unlock=True, share=True)
    connect("OS 0 reconnect", password, share=True)
    Path("locked").touch()
    Path("deny").touch()
    connect("unlock not confirmed", password, unlock=True)
finally:
    for process in reversed(processes):
        process.terminate()
        process.wait(timeout=3)
