import argparse
import curses
import json
import sys
from queue import Empty, Queue
from threading import Thread
from time import monotonic

from .api import Controller, Error

DELAY_WORKERS = 8


def start_group_delay(api, targets, events):
    work = Queue()
    for target in targets.items():
        work.put(target)

    def worker():
        while True:
            try:
                name, provider = work.get_nowait()
            except Empty:
                return
            try:
                ms = api.delay(name, provider)
            except Error:
                ms = None
            events.put(("delay", {name: ms}))

    # Keep polling live and let the TUI exit without waiting for slow requests.
    for _ in range(min(DELAY_WORKERS, len(targets))):
        Thread(target=worker, daemon=True).start()


def update_providers(api, names, commands, events):
    failures = []
    for index, name in enumerate(names, 1):
        events.put(("updating", f"更新订阅 {index}/{len(names)} · {name}"))
        try:
            api.update_provider(name)
        except Error as exc:
            failures.append(f"{name} · {str(exc).rsplit(' · ', 1)[-1]}")
    if failures:
        message = f"{len(failures)}/{len(names)} 个订阅更新失败 · " + "，".join(failures)
    else:
        message = f"订阅已更新 · {names[0]}" if len(names) == 1 else f"已更新全部 {len(names)} 个订阅"
    commands.put(("updated", message))


def poll(api, commands, events):
    """Serialize configuration changes and snapshots while group probes run independently."""
    next_snapshot = next_stats = 0
    while True:
        try:
            job = commands.get(timeout=max(0, min(next_snapshot, next_stats) - monotonic()))
        except Empty:
            job = None
        if job:
            action, *args = job
            if action == "group_delay":
                start_group_delay(api, args[0], events)
                continue
            if action == "update":
                Thread(target=update_providers, args=(api, args[0], commands, events), daemon=True).start()
                continue
            try:
                if action == "select":
                    api.select(*args)
                    message = f"{args[0]} → {args[1]}"
                elif action == "mode":
                    api.set_mode(*args)
                    message = f"已切换到 {args[0]} 模式"
                elif action == "updated":
                    message = args[0]
                elif action == "delay":
                    ms = api.delay(*args)
                    events.put(("delay", {args[0]: ms}))
                    message = f"{args[0]} · {ms} ms" if ms else f"{args[0]} · 超时"
                else:
                    message = "正在刷新…"
                events.put(("done", message))
            except Error as exc:
                events.put(("done", f"操作失败 · {exc}"))
            next_snapshot = next_stats = 0
        if monotonic() >= next_snapshot:
            try:
                events.put(("snapshot", api.snapshot()))
                next_snapshot = monotonic() + 10
            except Error as exc:
                events.put(("error", str(exc)))
                next_snapshot = monotonic() + 4
        if monotonic() >= next_stats:
            try:
                stats = api.request("/connections")
                events.put(("stats", (monotonic(), stats)))
            except Error as exc:
                events.put(("stats_error", str(exc)))
            next_stats = monotonic() + 2


def main(argv=None):
    parser = argparse.ArgumentParser(prog="q-clash", usage="%(prog)s [-h] [status]",
                                     description="直接运行打开 Clash 终端客户端，按 ? 查看快捷键。",
                                     epilog="配置文件 ~/.config/q-clash/config.json，支持 CLASH_SERVER 和 CLASH_SECRET。")
    sub = parser.add_subparsers(dest="command", metavar="命令")
    sub.add_parser("status", help="以 JSON 输出模式和各策略组的当前选择")
    args = parser.parse_args(argv)
    try:
        api = Controller.load()
        if args.command == "status":
            snapshot = api.snapshot()
            groups = {name: snapshot["proxies"][name].get("now") for name in snapshot["groups"]}
            print(json.dumps({"server": api.server, "mode": snapshot["mode"], "groups": groups},
                             ensure_ascii=False, indent=2))
            return 0
        if not sys.stdin.isatty() or not sys.stdout.isatty():
            raise Error("需要交互式终端，查询状态可用 q-clash status")
        from .ui import run
        commands, events = Queue(), Queue()
        Thread(target=poll, args=(api, commands, events), daemon=True).start()
        curses.wrapper(run, api.server, commands, events)
    except (Error, curses.error) as exc:
        print(f"q-clash: {exc}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130
    return 0
