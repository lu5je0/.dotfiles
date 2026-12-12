"""Prepare a fresh local module tree for GNOME Looking Glass."""

import argparse
import json
import os
from pathlib import Path
import shutil
import tempfile


def main():
    parser = argparse.ArgumentParser(description="生成 GNOME Looking Glass 扩展热更新指令")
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
    print(f"await (await import({json.dumps(helper.as_uri())})).reload({json.dumps(uuid)})")


if __name__ == "__main__":
    main()
