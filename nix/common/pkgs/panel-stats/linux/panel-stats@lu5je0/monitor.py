"""按面板请求采样，避免在 GNOME Shell 主线程中遍历 /proc 和读取设备。"""

from functools import cache
import json
import os
from pathlib import Path
import re
import signal
import subprocess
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
    return dict(vram=number(path / "device/mem_info_vram_used"),
                temperature=number(path / "temp1_input"),
                watts=power / 1_000_000 if power is not None else None)


def read_text(path):
    try:
        return path.read_text(errors="replace").strip()
    except OSError:
        return ""


@cache
def cpu_name():
    match = re.search(r"^(?:model name|Hardware)\s*:\s*(.+)$", read_text(Path("/proc/cpuinfo")), re.M)
    if not match:
        return ""
    name = re.sub(r"\((?:R|TM)\)|^\d+\w+ Gen | CPU @ .*$", "", match[1], flags=re.I)
    return " ".join(name.split())


@cache
def voltage_path():
    fallback = None
    for path in Path("/sys/class/hwmon").glob("hwmon*"):
        for label in path.glob("in[0-9]*_label"):
            name = re.sub(r"[ _-]", "", read_text(label).lower())
            if name in {"vcore", "cpuvcore", "cpuvdd", "vddcrcpu", "cpucorevoltage"}:
                return label.with_name(label.name.replace("_label", "_input"))
        # nct6775 驱动的 NCT6798 第一个输入为 CPUVC，其他芯片不猜测通道。
        if read_text(path / "name") == "nct6798" and not (path / "in0_label").exists():
            fallback = path / "in0_input"
    return fallback


def memory_spec(text):
    slots = {}
    for index, key, value in re.findall(
            r"^E:MEMORY_DEVICE_(\d+)_(TYPE|PRESENT|CONFIGURED_SPEED_MTS|SPEED_MTS)=(.+)$", text, re.M):
        slots.setdefault(index, {})[key] = value
    kinds, rates = set(), set()
    for slot in slots.values():
        if slot.get("PRESENT") == "0":
            continue
        kind = slot.get("TYPE", "").upper()
        if re.fullmatch(r"(?:LP)?DDR\d*X?", kind):
            kinds.add(kind)
        for key in ("CONFIGURED_SPEED_MTS", "SPEED_MTS"):
            rate = slot.get(key, "")
            if rate.isdigit() and 0 < int(rate) < 65535:
                rates.add(int(rate))
                break
    result = {}
    if len(kinds) == 1:
        result["memoryType"] = kinds.pop()
    if len(rates) == 1:
        result["memoryMTs"] = rates.pop()
    return result


@cache
def memory_hardware():
    return memory_spec(read_text(Path("/run/udev/data/+dmi:id")))


def core_counters(text):
    cores = []
    for line in text.splitlines():
        if re.match(r"cpu\d+ ", line):
            user, nice, system, idle, wait, irq, softirq, steal = map(int, line.split()[1:9])
            cores.append(dict(user=user + nice, system=system + irq + softirq + steal, idle=idle + wait))
    return cores


def memory_details(text):
    values = {name: int(kb) * 1024 for name, kb in re.findall(r"^(\w+):\s+(\d+) kB", text, re.M)}
    return dict(cached=values.get("Cached"), swap=values.get("SwapTotal", 0) - values.get("SwapFree", 0))


def process_io(pid):
    try:
        values = dict(line.split(": ") for line in Path(f"/proc/{pid}/io").read_text().splitlines())
        return dict(read=int(values["read_bytes"]), write=int(values["write_bytes"]))
    except (OSError, ValueError, KeyError):
        return {}


def output(*args):
    try:
        return subprocess.check_output(args, timeout=1, stderr=subprocess.DEVNULL, text=True, errors="replace")
    except (OSError, subprocess.SubprocessError):
        return ""


def wireless(text):
    result = {}
    for field, pattern, convert in (("ssid", r"SSID: (.+)", str), ("speed", r"tx bitrate: ([\d.]+)", float),
                                    ("signal", r"signal: (-?\d+)", int)):
        match = re.search(pattern, text)
        if match:
            result[field] = convert(match[1])
    return result


def connections():
    links = []
    ip = "/run/current-system/sw/bin/ip"
    try:
        addresses = json.loads(output(ip, "-j", "address", "show", "up") or "[]")
        routes = json.loads(output(ip, "-j", "route", "show", "default") or "[]")
    except ValueError:
        return links
    for item in addresses:
        name = item["ifname"]
        path = Path("/sys/class/net") / name
        if not (path / "device").exists() or item.get("operstate") == "DOWN":
            continue
        wifi = (path / "wireless").exists() or (path / "phy80211").exists()
        link = dict(name=name, wifi=wifi)
        for address in item.get("addr_info", []):
            if address.get("scope") == "global":
                link["address"] = address.get("local")
                if address["family"] == "inet":
                    break
        link["gateway"] = next((r.get("gateway") for r in routes if r.get("dev") == name), None)
        if wifi:
            link.update(wireless(output("/run/current-system/sw/bin/iw", "dev", name, "link")))
        else:
            link["speed"] = number(path / "speed")
            try:
                mode = (path / "duplex").read_text().strip()
                link["duplex"] = {"full": "全双工", "half": "半双工"}.get(mode)
            except OSError:
                pass
        links.append(link)
    return links


def samples(enabled, requests):
    gpu, fan = devices(enabled)
    previous, last = {}, 0
    for request in requests:
        page = str(request).strip()
        now = time.monotonic()
        elapsed, last = now - last, now
        sample = {}
        if "processes" in enabled or page in {"cpu", "disk", "memory"}:
            previous, sample["processes"] = processes(previous, elapsed)
        else:
            previous = {}
        if page == "disk":
            for row in sample["processes"]:
                row.update(process_io(row["pid"]))
        elif page == "cpu":
            sample["cpuName"] = cpu_name()
            path = voltage_path()
            mv = number(path) if path else None
            if mv and 0 < mv < 3000:
                sample["cpuVolts"] = mv / 1000
            sample["cores"] = core_counters(Path("/proc/stat").read_text())
        elif page == "memory":
            sample.update(memory_hardware())
            sample.update(memory_details(Path("/proc/meminfo").read_text()))
        elif page == "connection":
            sample["links"] = connections()
        if "disk" in enabled:
            fs = os.statvfs("/")
            sample["total"] = fs.f_blocks * fs.f_frsize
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
