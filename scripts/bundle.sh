#!/usr/bin/env bash
# Builds a release binary and wraps it in build/Lossless.app (ad-hoc signed).
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product Lossless
BIN_DIR="$(swift build -c release --show-bin-path)"

APP="build/Lossless.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Lossless" "$APP/Contents/MacOS/Lossless"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [[ -f Resources/AppIcon.icns ]]; then
    cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"
fi

codesign --force --sign - "$APP"
echo "Built $APP"
echo "Install with:  cp -R $APP /Applications/"
