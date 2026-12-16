#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source="$PWD/tmp/PrintShop.png"
iconset="$PWD/tmp/LudicrousPDF.iconset"
mkdir -p "$iconset"
swift -O -module-cache-path "$PWD/tmp/swift-module-cache" scripts/render-print-shop.swift assets/AppIcon-source.png "$source"
for points in 16 32 128 256 512; do
  /usr/bin/sips -z "$points" "$points" "$source" --out "$iconset/icon_${points}x${points}.png" >/dev/null
  pixels=$((points * 2))
  /usr/bin/sips -z "$pixels" "$pixels" "$source" --out "$iconset/icon_${points}x${points}@2x.png" >/dev/null
done
/usr/bin/sips -z 1024 1024 "$source" --out assets/AppIcon.png >/dev/null
/usr/bin/iconutil -c icns "$iconset" -o macos/Resources/AppIcon.icns

# Wrap the same PNG renditions in an ICO directory for the Windows app and installer.
python3 - "$iconset" <<'ICO'
import struct, sys
from pathlib import Path
folder = Path(sys.argv[1])
sizes = [16, 32, 64, 128, 256]
images = [(folder / ("icon_32x32@2x.png" if n == 64 else f"icon_{n}x{n}.png")).read_bytes()
          for n in sizes]
directory = bytearray(struct.pack("<HHH", 0, 1, len(images)))
offset = 6 + 16 * len(images)
for n, image in zip(sizes, images):
    directory.extend(struct.pack("<BBBBHHII", n % 256, n % 256, 0, 0, 1, 32, len(image), offset))
    offset += len(image)
Path("windows/LudicrousPDF.ico").write_bytes(directory + b"".join(images))
ICO
