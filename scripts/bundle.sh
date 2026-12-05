#!/usr/bin/env bash
# Builds a release binary and wraps it in build/PurePlay.app (ad-hoc signed), with the
# Sparkle framework embedded for in-app updates.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product PurePlay
BIN_DIR="$(swift build -c release --show-bin-path)"

APP="build/PurePlay.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/PurePlay" "$APP/Contents/MacOS/PurePlay"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [[ -f Resources/AppIcon.icns ]]; then
    cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"
fi

# Sparkle (in-app updates). Its framework keeps Sparkle's own signature; ditto keeps the
# framework's symlinks intact.
mkdir -p "$APP/Contents/Frameworks"
ditto "$BIN_DIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"

codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP"
echo "Install with:  cp -R $APP /Applications/"
