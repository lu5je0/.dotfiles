"""Reload a trusted GNOME extension after the user enables unsafe-mode."""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time


def reload_extension(helper, uuid, wait):
    code = f"import({json.dumps(helper.as_uri())}).then(m => m.reload({json.dumps(uuid)}))"
    command = ["busctl", "--user", "--json=short", "call", "org.gnome.Shell",
               "/org/gnome/Shell", "org.gnome.Shell", "Eval", "s", code]
    deadline = time.monotonic() + (60 if wait else 0)
    while True:
        output = subprocess.check_output(command, text=True)
        success, result = json.loads(output)["data"]
        if success:
            message = json.loads(result)
            if message != f"OK · {uuid}":
                raise SystemExit(f"未确认更新结果：{message}")
            print(message)
            return
        if result:
            raise SystemExit(result)
        # 只有明确拒绝执行时才等待。执行失败、超时或结果未知时均不重复提交。
        if time.monotonic() >= deadline:
            shutil.rmtree(helper.parent)
            raise SystemExit("未执行更新。请在 Looking Glass → Flags 中开启 unsafe-mode。")
        time.sleep(0.5)


def main():
    parser = argparse.ArgumentParser(description="热更新 GNOME 扩展，保持 unsafe-mode 状态不变")
    parser.add_argument("--wait", action="store_true", help="最多等待 60 秒，供用户在 Looking Glass 中开启开关")
    parser.add_argument("directory", type=Path, help="包含 metadata.json 和 extension.js 的扩展目录")
    args = parser.parse_args()
    source = args.directory.resolve()
    try:
        metadata = json.loads((source / "metadata.json").read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        parser.error(str(error))
    uuid = source.name
    if not isinstance(metadata, dict) or metadata.get("uuid") != uuid:
        parser.error("目录名必须与 metadata.json 中的 uuid 一致")
    if not (source / "extension.js").is_file():
        parser.error("缺少 extension.js")

    # 保留整个模块树，确保同一会话中的下一次 import 也能读到更新的依赖。
    root = Path(tempfile.mkdtemp(prefix="gnome-reload-", dir=os.getenv("XDG_RUNTIME_DIR")))
    helper = root / "reload.js"
    try:
        shutil.copytree(source, root / uuid)
        shutil.copyfile(Path(__file__).with_name("reload.js"), helper)
    except OSError:
        shutil.rmtree(root)
        raise
    try:
        reload_extension(helper, uuid, args.wait)
    except (OSError, subprocess.CalledProcessError, ValueError, KeyError) as error:
        raise SystemExit(f"无法确认热更新结果：{error}") from error


if __name__ == "__main__":
    main()
