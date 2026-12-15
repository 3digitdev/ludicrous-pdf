#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source="$PWD/macos/Resources/AppIcon-source.png"
iconset="$PWD/tmp/LudicrousPDF.iconset"
mkdir -p "$iconset"
for points in 16 32 128 256 512; do
  /usr/bin/sips -z "$points" "$points" "$source" --out "$iconset/icon_${points}x${points}.png" >/dev/null
  pixels=$((points * 2))
  /usr/bin/sips -z "$pixels" "$pixels" "$source" --out "$iconset/icon_${points}x${points}@2x.png" >/dev/null
done
/usr/bin/sips -z 1024 1024 "$source" --out macos/Resources/AppIcon.png >/dev/null
/usr/bin/iconutil -c icns "$iconset" -o macos/Resources/AppIcon.icns
