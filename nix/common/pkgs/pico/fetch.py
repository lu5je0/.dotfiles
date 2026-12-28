"""Verify and pin pico desktop releases, with support for legacy private Actions artifacts."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import tempfile

PUBLIC_RELEASES = "https://github.com/lu5je0/pico/releases/download"
REPO = "lu5je0/paw-ssh"  # Legacy private Actions only
LOCK = Path(__file__).resolve().with_name("release.json")
PACKAGES = {
    "x86_64-linux": ("pico-linux-x86_64", ".tar.gz"),
    "aarch64-darwin": ("pico-macos-aarch64", ".zip"),
}


def run_metadata(run):
    def api(path):
        return subprocess.check_output(
            ["gh", "api", "--hostname", "github.com", f"repos/{REPO}/{path}"],
            text=True,
        )

    info = json.loads(api(f"actions/runs/{run}"))
    if not (
        info["id"] == run
        and info["path"] == ".github/workflows/desktop.yml"
        and info["event"] in ("push", "workflow_dispatch")
        and info["head_repository"]["full_name"] == REPO
        and info["head_branch"] == "master"
        and info["conclusion"] == "success"
        and re.fullmatch("[0-9a-f]{40}", info["head_sha"])
    ):
        raise SystemExit("需要 pico 私有仓库 master 上成功的 desktop.yml 运行")
    commit = info["head_sha"]
    cargo = subprocess.check_output(
        ["gh", "api", "--hostname", "github.com", "-H", "Accept: application/vnd.github.raw+json",
         f"repos/{REPO}/contents/desktop/Cargo.toml?ref={commit}"],
        text=True,
    )
    match = re.search(r'(?m)^version\s*=\s*"(\d+\.\d+\.\d+)"\s*$', cargo)
    if not match:
        raise SystemExit("无法读取桌面端版本")
    return {"version": match[1], "run": run, "commit": commit, "artifacts": {}}


def verify(directory, system, release, update, local):
    artifact, ext = PACKAGES[system]
    name = artifact + ext
    if not local and "tag" in release:
        tag = release["tag"]
        if tag != "desktop-v" + release["version"] or not re.fullmatch(r"desktop-v[0-9]+[.][0-9]+[.][0-9]+", tag):
            raise SystemExit("无效的 pico 桌面版本标签")
        directory.mkdir()
        for filename in (name, name + ".sha256"):
            subprocess.run(
                ["curl", "--disable", "--fail", "--silent", "--show-error", "--location",
                 "--proto", "=https", "--retry", "2", "--max-time", "300",
                 "--output", str(directory / filename), f"{PUBLIC_RELEASES}/{tag}/{filename}"],
                check=True,
            )
    elif not local:
        subprocess.run(
            ["gh", "run", "download", str(release["run"]), "--repo", f"github.com/{REPO}",
             "--name", artifact, "--dir", str(directory)],
            check=True,
        )
    path = directory / name
    if path.is_symlink() or not path.is_file():
        raise SystemExit(f"未找到 {name}")
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    sha = digest.hexdigest()
    if not local:
        checksum = (directory / (name + ".sha256")).read_text().split()
        if checksum != [sha, name]:
            raise SystemExit(f"{name} 与发布的 SHA-256 校验文件不匹配")
    entry = {"name": name, "sha256": sha}
    if update:
        release["artifacts"][system] = entry
    elif entry != release["artifacts"][system]:
        raise SystemExit(f"{name} 与 release.json 不匹配，未导入")
    return path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sources = parser.add_mutually_exclusive_group()
    sources.add_argument("--local", type=Path, help="从指定目录校验并导入本机压缩包，无需联网")
    sources.add_argument("--update", metavar="VERSION", help="锁定公开桌面版本（如 0.1.8）或旧版私有 Actions 运行 ID")
    args = parser.parse_args()
    if args.update is not None:
        match = re.fullmatch(r"(?:desktop-v)?([0-9]+[.][0-9]+[.][0-9]+)", args.update)
        if match:
            version = match[1]
            release = {"version": version, "tag": "desktop-v" + version, "artifacts": {}}
        elif re.fullmatch(r"[1-9][0-9]*", args.update):
            release = run_metadata(int(args.update))
        else:
            parser.error("请提供桌面版本号、desktop-v 标签或旧版 Actions 运行 ID")
        systems = list(PACKAGES)
    else:
        if not LOCK.is_file():
            parser.error("尚未锁定 pico 产物，请先运行 fetch.py --update VERSION")
        release = json.loads(LOCK.read_text())
        arch = {"arm64": "aarch64"}.get(platform.machine(), platform.machine())
        system = f"{arch}-{platform.system().lower()}"
        if system not in PACKAGES:
            parser.error(f"pico 不支持 {system}")
        systems = [system]
    with tempfile.TemporaryDirectory(prefix="pico-nix-") as work:
        files = [
            verify(args.local or Path(work) / system, system, release, args.update, args.local)
            for system in systems
        ]
        for path in files:
            subprocess.run(["nix", "store", "add", "--mode", "flat", str(path.resolve())], check=True)
    if args.update:
        # Only replace the pin after both archives have passed verification and import.
        with tempfile.NamedTemporaryFile("w", dir=LOCK.parent, delete=False) as output:
            json.dump(release, output, indent=2)
            output.write("\n")
        os.chmod(output.name, 0o644)
        os.replace(output.name, LOCK)
    source = release.get("tag") or release["commit"][:12]
    print(f"pico {release['version']} · {source} · {', '.join(systems)}")


if __name__ == "__main__":
    main()
