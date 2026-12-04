#!/usr/bin/env bash
# Builds the app icon from square artwork (ideally 1024x1024 or larger, full-bleed,
# no rounded corners). Writes Resources/AppIcon.png and Resources/AppIcon.icns,
# which scripts/bundle.sh then puts in the app.
#
#   ./scripts/make-icon.sh ~/Downloads/pureplay-artwork.png
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -ne 1 || ! -f "$1" ]]; then
    echo "usage: $0 <square-artwork.png>" >&2
    exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

swift scripts/make-icon.swift "$1" Resources/AppIcon.png

ICONSET="$WORK/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    sips -z $size $size Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z $double $double Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o Resources/AppIcon.icns

echo "Wrote Resources/AppIcon.png and Resources/AppIcon.icns"
echo "Rebuild the app with: ./scripts/bundle.sh"
