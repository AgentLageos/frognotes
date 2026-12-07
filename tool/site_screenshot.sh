#!/usr/bin/env bash
# Captures the connected Android device's screen for the project page (site/).
# Usage: tool/site_screenshot.sh <name>   -> site/img/<name>.webp (landscape, 1440 px wide)
set -euo pipefail
name=${1:?usage: tool/site_screenshot.sh <name>}
tmp=$(mktemp --suffix=.png)
trap 'rm -f "$tmp"' EXIT
adb exec-out screencap -p > "$tmp"
# height of the status bar, cropped off
top=$(adb shell dumpsys window | grep -m1 -o 'type=statusBars frame=\[0,0\]\[[0-9]*,[0-9]*' | grep -o '[0-9]*$' || echo 0)
python3 - "$tmp" "site/img/$name.webp" "${top:-0}" <<'PY'
import sys
from PIL import Image
img = Image.open(sys.argv[1]).convert("RGB")
top = int(sys.argv[3])
if img.height > img.width:
    sys.exit(f"screen is portrait ({img.width}x{img.height}); rotate the device to landscape")
img = img.crop((0, top, img.width, img.height))  # without the system status bar
img = img.resize((1440, round(1440 * img.height / img.width)), Image.LANCZOS)
img.save(sys.argv[2], "WEBP", quality=82, method=6)
print(sys.argv[2], img.size)
PY
