"""q-cpuz-benchmark 的本地负载。每个线程独立计算并与预热批次核对。"""

import ctypes
import json
import math
import os
import platform
import shlex
import subprocess
import sys
import tempfile
import threading
import time
from collections import deque
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def load_kernel(name):
    # 渲染固定舍入规则。FPU 则允许硬件融合乘加，尽量利用本机向量单元。
    target = "-mcpu=native" if platform.machine().lower() in ("arm64", "aarch64") else "-march=native"
    # 禁用自动展开，避免 Clang 在 FPU 内循环耗尽向量寄存器。显式展开仍保留。
    flags = ["-ffp-contract=fast", "-fno-unroll-loops"] if name == "fpu" else ["-ffp-contract=off"]
    compiler = shlex.split(os.environ.get("CC") or "cc")
    with tempfile.TemporaryDirectory(prefix="q-cpuz-") as directory:
        lib = Path(directory) / "kernels.so"
        build = subprocess.run([
            *compiler, "-O3", target, *flags, "-fno-math-errno",
            "-shared", "-fPIC", Path(__file__).with_name("kernels.c"), "-lm", "-o", lib,
        ])
        if build.returncode:
            raise RuntimeError("编译本地负载失败，请检查 CC（需要 GCC 或 Clang）")
        # CDLL 在调用期间释放 GIL，加载后可立即删除临时文件。
        kernel = getattr(ctypes.CDLL(str(lib)), name)
    kernel.argtypes = [ctypes.POINTER(ctypes.c_double)]
    kernel.restype = ctypes.c_uint64
    return kernel


def cpu_name():
    try:
        if sys.platform == "darwin":
            return subprocess.check_output(
                ["sysctl", "-n", "machdep.cpu.brand_string"], text=True
            ).strip()
        fields = {}
        for line in Path("/proc/cpuinfo").read_text().splitlines():
            key, _, value = line.partition(":")
            fields.setdefault(key.strip(), value.strip())
        for key in ("model name", "Hardware", "Processor"):
            if fields.get(key):
                return fields[key]
    except (OSError, subprocess.CalledProcessError):
        pass
    return platform.machine()


class Panel:
    """与 cpuz-bench 一致，保留已完成的行，只刷新当前轮次。"""

    def __init__(self, duration_ms, passes):
        self.duration = duration_ms / 1000
        self.passes = passes
        self.started = time.monotonic()
        self.scores = {}

    def show(self, active, seconds, score, done=False):
        prefix = f"\033[{len(self.passes)}A" if self.scores else ""
        self.scores[active] = score
        spin = "-\\|/"[int((time.monotonic() - self.started) * 10) % 4]
        lines = []
        for key in self.passes:
            label = "Single Thread" if key == "single" else "Multi  Thread"
            current = key == active
            fraction = min(seconds / self.duration, 1) if current and not done else float(key in self.scores)
            filled = int(24 * fraction + 0.5)
            cursor = spin if current and not done and filled < 24 else ""
            bar = "=" * filled + cursor
            value = f"{self.scores[key]:6.1f}" if key in self.scores else "     -"
            timer = f"{seconds:5.1f}s/{self.duration:4.1f}s" if current else " " * 12
            lines.append(f"\r\033[2K  {label} [{bar:24}] {fraction:4.0%}  score {value}  {timer}")
        print(prefix + "\n".join(lines), flush=True)


def measure(kernel, threads, opts, unit, label, panel):
    reference = ctypes.c_double()
    work = kernel(reference)
    if not work or not math.isfinite(reference.value) or reference.value <= 0:
        raise RuntimeError("预热计算返回异常结果")
    if opts.algorithm == "raytrace" and not math.isclose(reference.value, 27249.33486898792, rel_tol=1e-10):
        raise RuntimeError("渲染结果与固定场景参考值不一致")

    start = threading.Event()
    stop = threading.Event()
    counts = [0] * threads

    def worker(i):
        result = ctypes.c_double()
        start.wait()
        while not stop.is_set():
            if kernel(result) != work or result.value != reference.value:
                stop.set()
                raise RuntimeError(f"线程 {i + 1} 的计算结果与预热不一致")
            counts[i] += 1

    def rate(seconds, batches):
        return batches * work / seconds / (1e9 if unit == "GFLOPS" else 1e6)

    with ThreadPoolExecutor(max_workers=threads) as pool:
        try:
            workers = [pool.submit(worker, i) for i in range(threads)]
            begin = time.monotonic()
            deadline = begin + opts.duration_ms / 1000
            samples = deque([(begin, 0)])
            window = max(0.25, min(opts.duration_ms / 4000, 1.0))
            start.set()
            interval = opts.live_interval_ms / 1000 if panel else math.inf
            while (remaining := deadline - time.monotonic()) > 0:
                if stop.wait(min(remaining, interval)):
                    break
                if panel:
                    now, total = time.monotonic(), sum(counts)
                    if now >= deadline:
                        break
                    samples.append((now, total))
                    while len(samples) > 2 and samples[1][0] <= now - window:
                        samples.popleft()
                    last, previous = samples[0]
                    panel.show(label, now - begin, rate(now - last, total - previous))
        finally:
            stop.set()
            start.set()
        for future in workers:
            future.result()
        elapsed = time.monotonic() - begin
    batches = sum(counts)
    score = round(rate(elapsed, batches), 3)
    if panel:
        panel.show(label, elapsed, score, done=True)
    return {"threads": threads, "elapsed_ms": round(elapsed * 1000, 1), "score": score}, batches * work


def print_report(report, title, totals, quiet):
    if not quiet:
        print(f"=== {title} ===")
    for key, label in (("single", "CPU (Single Thread)"), ("multi", "CPU (Multi Thread)")):
        if key not in report:
            continue
        result = report[key]
        line = f"{label:<20}: {result['score']:8.3f}"
        if quiet:
            print(f"{line} {report['unit']}")
        else:
            threads = f", {result['threads']} threads" if key == "multi" else ""
            kind = "samples" if report["mode"] == "raytrace" else "FLOP"
            print(f"{line}   ({totals[key]} {kind} in {result['elapsed_ms']:.0f} ms{threads}, built-in engine)")
    if not quiet and "multi" in report and report.get("single", {}).get("score"):
        ratio = report["multi"]["score"] / report["single"]["score"]
        print(f"Multi / Single      : {ratio:8.2f}x")


def run(opts):
    cpus = len(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else os.cpu_count() or 1
    opts.threads = opts.threads or cpus
    if opts.threads > cpus:
        raise RuntimeError(f"--threads 超过当前可用的 {cpus} 个逻辑核")
    opts.duration_ms = opts.duration_ms or 5000
    live = bool(opts.live_interval_ms)
    unit = "MSamples/s" if opts.algorithm == "raytrace" else "GFLOPS"
    kernel = load_kernel(opts.algorithm)
    passes = {}
    if not opts.multi_only:
        passes["single"] = 1
    if not opts.single_only:
        passes["multi"] = opts.threads

    report = {"mode": opts.algorithm, "stress": opts.stress, "unit": unit, "arch": platform.machine()}
    name = "RayTrace" if opts.algorithm == "raytrace" else "FPU"
    source = "256x192 ray tracing" if opts.algorithm == "raytrace" else "FP64 vector multiply-subtract"
    title = f"{name} Benchmark ({unit})"
    if not (opts.quiet or opts.json):
        print(f"q-cpuz-benchmark - {name} benchmark ({unit})")
        print(f"CPU      : {cpu_name()}")
        print(f"Source   : built-in {source} kernel")
        suffix = ", live score" if live else ""
        print(f"Settings : {opts.threads} threads, {opts.duration_ms} ms/pass{suffix}\n", flush=True)

    panel = Panel(opts.duration_ms, passes) if live else None
    totals = {}
    for label, threads in passes.items():
        report[label], totals[label] = measure(kernel, threads, opts, unit, label, panel)
    if panel:
        print()
    if opts.json:
        print(json.dumps(report))
    else:
        print_report(report, title, totals, opts.quiet)
