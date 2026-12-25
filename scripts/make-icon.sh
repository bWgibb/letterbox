#!/bin/bash
# Draws the app icon on a Mac and writes Resources/AppIcon.icns. Only needed when the icon changes.
# Needs python3 with Pillow and numpy.
set -euo pipefail
cd "$(dirname "$0")/.."
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
python3 scripts/icon.py "$t/AppIcon.iconset"
iconutil -c icns "$t/AppIcon.iconset" -o Resources/AppIcon.icns
