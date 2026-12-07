#!/usr/bin/env bash
# Builds the demo notes for the project page screenshots into build/site_demo/ and, with --push,
# copies them to the connected Android device (/sdcard/Download/frognotes-demo/), from where
# they are imported with the file manager's import button.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=build/site_demo
mkdir -p "$out"
python3 tool/site_demo/slides.py "$out/rc_filters"
BN_OUT=$out flutter test tool/site_demo/site_demo_documents_test.dart
if [[ "${1:-}" == "--push" ]]; then
  adb shell mkdir -p /sdcard/Download/frognotes-demo
  adb push "$out"/*.bnf /sdcard/Download/frognotes-demo/
  # The system file picker lists Downloads from the media index; pushed files are not in it yet.
  for f in "$out"/*.bnf; do
    name=$(basename "$f")
    adb shell "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d 'file:///sdcard/Download/frognotes-demo/${name// /%20}'" >/dev/null
  done
fi
