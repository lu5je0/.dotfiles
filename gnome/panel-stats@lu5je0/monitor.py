"""按面板请求采样，避免在 GNOME Shell 主线程中遍历 /proc 和读取设备。"""

import json
import os
from pathlib import Path
import re
import signal
import sys
import time

TICKS = os.sysconf("SC_CLK_TCK")
PAGE = os.sysconf("SC_PAGE_SIZE")
PROTECTED = {"gnome-shell", "systemd", "Xwayland", "dbus-broker", "dbus-daemon",
             "gdm-wayland-ses", "gnome-keyring-d", "gnome-keyring-daemon"}


def process_stat(text):
    # comm 可包含空格和右括号。后面的字段从 state（第 3 列）开始。
    name, _, rest = text.rpartition(") ")
    fields = rest.split()
    return (name.partition("(")[2], int(fields[11]) + int(fields[12]),
            int(fields[19]), int(fields[21]) * PAGE)


def process_name(pid, name):
    # Linux comm 最多保留 15 个字节，Nix 包装名常常在 -wrapped 中间截断。
    if name.startswith(".") or len(name) >= 15:
        try:
            exe = os.path.basename(os.readlink(f"/proc/{pid}/exe")).removesuffix(" (deleted)")
            if exe.startswith(name):
                name = exe
        except OSError:
            pass
    return " ".join(name.lstrip(".").split()).removesuffix("-wrapped")


def allowed(pid, uid, name):
    return (pid > 1 and uid == os.getuid() and pid not in (os.getpid(), os.getppid())
            and name not in PROTECTED and not name.startswith(("gnome-shell", "gnome-session",
                                                              "gnome-keyring", "gdm-")))


def terminate(pid, start):
    # 先固定进程句柄，再验证启动时间和归属，PID 被重用时不向新进程发信号。
    fd = os.pidfd_open(pid)
    try:
        path = f"/proc/{pid}/stat"
        with open(path, errors="replace") as stream:
            name, _, current, _ = process_stat(stream.read())
            if start != current or not allowed(pid, os.fstat(stream.fileno()).st_uid, process_name(pid, name)):
                raise PermissionError("进程已变化或受保护")
        signal.pidfd_send_signal(fd, signal.SIGTERM)
    finally:
        os.close(fd)


def processes(before, elapsed):
    counters = {}
    rows = []
    for entry in os.scandir("/proc"):
        if not entry.name.isdigit() or int(entry.name) == os.getpid():
            continue
        pid = int(entry.name)
        try:
            with open(f"{entry.path}/stat", errors="replace") as stream:
                name, ticks, start, rss = process_stat(stream.read())
                if rss <= 0:
                    continue
                uid = os.fstat(stream.fileno()).st_uid
        except (OSError, ValueError, IndexError):
            continue
        key = (pid, start)
        counters[key] = ticks
        cpu = None
        if key in before and elapsed > 0:
            cpu = round(100 * max(0, ticks - before[key]) / (TICKS * elapsed), 1)
        name = process_name(pid, name)
        rows.append(dict(pid=pid, name=name, start=start, cpu=cpu,
                         rss=rss, canEnd=allowed(pid, uid, name)))
    return counters, rows


def disk_counters(text):
    disks = {}
    for line in text.splitlines():
        parts = line.split()
        # 只取整盘，排除分区、loop、zram 和设备映射层的重复统计。
        if len(parts) >= 10 and re.fullmatch(r"(?:nvme\d+n\d+|[sv]d[a-z]+|xvd[a-z]+|mmcblk\d+)", parts[2]):
            disks[parts[2]] = (int(parts[5]), int(parts[9]))
    return disks


def disk_rates(before, after, elapsed):
    shared = before.keys() & after.keys()
    if elapsed <= 0 or not shared:
        return None
    return {key: round(sum(max(0, after[d][i] - before[d][i]) for d in shared) * 512 / elapsed)
            for i, key in enumerate(("read", "write"))}


def number(path):
    try:
        return int(path.read_text())
    except (OSError, ValueError):
        return None


def devices(enabled):
    gpu = None
    fans = []
    if not enabled.intersection({"gpu", "fan"}):
        return None, None
    for path in Path("/sys/class/hwmon").glob("hwmon*"):
        try:
            driver = (path / "name").read_text().strip()
        except OSError:
            continue
        if "gpu" in enabled and driver == "amdgpu":
            gpu = path
        elif "fan" in enabled and driver.startswith(("nct", "it87", "asus", "thinkpad", "dell_smm")):
            fans.extend(sorted(path.glob("fan[0-9]*_input")))
    # 优先选择有转速的主板接口，固定通道，停转时也显示 0。
    fan = next((f for f in fans if number(f)), None)
    if not fan:
        fan = next((f for f in fans if number(f) is not None), None)
    return gpu, fan


def gpu_stats(path):
    if not path:
        return {}
    power = number(path / "power1_average")
    if power is None:
        power = number(path / "power1_input")
    return dict(busy=number(path / "device/gpu_busy_percent"),
                vram=number(path / "device/mem_info_vram_used"),
                temperature=number(path / "temp1_input"),
                watts=power / 1_000_000 if power is not None else None)


def samples(enabled, requests):
    gpu, fan = devices(enabled)
    previous, disks, last = {}, {}, 0
    for _ in requests:
        now = time.monotonic()
        elapsed, last = now - last, now
        sample = {}
        if "processes" in enabled:
            previous, sample["processes"] = processes(previous, elapsed)
        if "disk" in enabled:
            current = disk_counters(Path("/proc/diskstats").read_text())
            sample["disk"] = disk_rates(disks, current, elapsed)
            disks = current
            fs = os.statvfs("/")
            sample["free"] = fs.f_bavail * fs.f_frsize
        if "gpu" in enabled:
            sample["gpu"] = gpu_stats(gpu)
        if fan:
            sample["rpm"] = number(fan)
            sample["fan"] = fan.name[3:-6]
        yield sample


if __name__ == "__main__":
    if sys.argv[1:2] == ["--watch"]:
        for sample in samples(set(sys.argv[2:]), sys.stdin):
            print(json.dumps(sample, separators=(",", ":")), flush=True)
    elif len(sys.argv) == 4 and sys.argv[1] == "--terminate":
        try:
            terminate(int(sys.argv[2]), int(sys.argv[3]))
        except (ValueError, OSError) as error:
            sys.exit(str(error))
    else:
        sys.exit(2)
