"""在 Adwaita 的 Xcursor 文件中补入 GNOME Shell 的 42px 光标，保留原有尺寸。"""

import io
import json
import struct
import subprocess
import sys
from pathlib import Path

from PIL import Image

IMAGE_TYPE = 0xFFFD0002
TOC = struct.Struct("<3I")
IMAGE_HEADER = struct.Struct("<9I")
PIXELS = 25 * (5 / 3)
SIZE = round(PIXELS)


def render_frame(folder, frame):
    # 与 GNOME Shell 的 st-cursor.c 一致，保留 SVG 边距，画布和热点向下取整。
    # 42 是名义尺寸，32×32 的 SVG 实际绘制为 55×55，默认箭头热点为 (13, 12)。
    scale = PIXELS / frame["nominal_size"]
    side = int(32 * scale)
    png = subprocess.check_output([
        "rsvg-convert", "--zoom", str(scale),
        "--page-width", str(side), "--page-height", str(side),
        folder / frame["filename"],
    ])
    image = Image.open(io.BytesIO(png)).convert("RGBa")
    header = IMAGE_HEADER.pack(
        IMAGE_HEADER.size, IMAGE_TYPE, SIZE, 1, *image.size,
        int(frame["hotspot_x"] * scale), int(frame["hotspot_y"] * scale),
        frame.get("delay", 0),
    )
    return header + image.tobytes("raw", "BGRa")


def add_size(data, folder):
    magic, header, version, count = struct.unpack_from("<4s3I", data)
    assert magic == b"Xcur" and header == 16
    start = header + count * TOC.size
    entries = list(TOC.iter_unpack(data[header:start]))
    if any(kind == IMAGE_TYPE and size == SIZE for kind, size, _ in entries):
        return data

    metadata = json.loads((folder / "metadata.json").read_text())
    frames = [render_frame(folder, frame) for frame in metadata]
    # 扩展索引后整体平移原始数据块，新帧按原顺序追加到末尾。
    shift = len(frames) * TOC.size
    result = bytearray(struct.pack("<4s3I", magic, header, version, count + len(frames)))
    for kind, size, pos in entries:
        result.extend(TOC.pack(kind, size, pos + shift))
    offset = len(data) + shift
    for frame in frames:
        result.extend(TOC.pack(IMAGE_TYPE, SIZE, offset))
        offset += len(frame)
    return result + data[start:] + b"".join(frames)


source, scalable, target = map(Path, sys.argv[1:])
target.mkdir(parents=True)
for cursor in source.iterdir():
    dest = target / cursor.name
    if cursor.is_symlink():
        dest.symlink_to(cursor.readlink())
    else:
        dest.write_bytes(add_size(cursor.read_bytes(), scalable / cursor.name))
