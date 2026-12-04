#!/usr/bin/env bash
# Builds a drag-to-install disk image: build/PurePlay-<version>.dmg
# containing PurePlay.app, an Applications shortcut and a short note on
# opening an app that isn't notarized.
#
#   ./scripts/make-dmg.sh
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/bundle.sh

APP="build/PurePlay.app"
VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")"
VOLUME="PurePlay"
DMG="build/PurePlay-$VERSION.dmg"

WORK="$(mktemp -d)"
MOUNT=""
cleanup() {
    [[ -n "$MOUNT" ]] && hdiutil detach "$MOUNT" -quiet -force 2>/dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

# hdiutil occasionally fails with "Resource busy" on CI machines; retry a few times.
retry() {
    local attempt
    for attempt in 1 2 3 4 5; do
        "$@" && return 0
        echo "  $1 failed (attempt $attempt), retrying…" >&2
        sleep $((attempt * 2))
    done
    return 1
}

STAGING="$WORK/$VOLUME"
mkdir -p "$STAGING"
cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
cat > "$STAGING/If PurePlay won't open.txt" <<'NOTE'
PurePlay isn't notarized by Apple yet, so the first time you open it macOS
may say it can't verify the developer.

To open it anyway:
  1. Drag PurePlay into Applications and try to open it once.
  2. Open System Settings → Privacy & Security.
  3. Scroll down to the message about PurePlay and click "Open Anyway".
  4. Confirm. From then on it opens normally.

PurePlay runs on Apple Silicon Macs (M1 or newer) with macOS 14 or later.
NOTE

# Build read-write first so the volume can get PurePlay's icon, then compress.
RW="$WORK/rw.dmg"
retry hdiutil create -quiet -volname "$VOLUME" -srcfolder "$STAGING" -fs HFS+ -format UDRW -ov "$RW"

if [[ -f Resources/AppIcon.icns ]] && command -v SetFile >/dev/null; then
    MOUNT="$WORK/mount"
    mkdir -p "$MOUNT"
    retry hdiutil attach "$RW" -quiet -nobrowse -noautoopen -mountpoint "$MOUNT"
    cp Resources/AppIcon.icns "$MOUNT/.VolumeIcon.icns"
    SetFile -a C "$MOUNT"
    retry hdiutil detach "$MOUNT" -quiet
    MOUNT=""
fi

rm -f "$DMG"
retry hdiutil convert -quiet "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG"
hdiutil verify -quiet "$DMG"

echo "Built $DMG ($(du -h "$DMG" | cut -f1 | xargs))"
