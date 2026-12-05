#!/usr/bin/env bash
# Writes the Sparkle update feed (appcast.xml) for one release DMG.
#
#   ./scripts/make-appcast.sh <dmg> <download-url> <release-notes.md> [output]
#
# Version numbers come from the built app's Info.plist. The DMG is signed with the
# update key (Keychain locally, SPARKLE_PRIVATE_KEY on CI).
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -lt 3 ]]; then
    echo "usage: $0 <dmg> <download-url> <release-notes.md> [output]" >&2
    exit 1
fi
DMG="$1" URL="$2" NOTES="$3" OUT="${4:-build/appcast.xml}"

PLIST="build/PurePlay.app/Contents/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST")"
BUILD="$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$PLIST")"
MIN_OS="$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$PLIST")"
LENGTH="$(stat -f %z "$DMG")"
SIGNATURE="$(swift scripts/update-signing.swift sign "$DMG")"
DATE="$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")"

# Release notes go in as Markdown; "]]>" can't appear inside CDATA.
NOTES_TEXT="$(sed 's/]]>/]]]]><![CDATA[>/g' "$NOTES")"

cat > "$OUT" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>PurePlay</title>
    <item>
      <title>PurePlay $VERSION</title>
      <pubDate>$DATE</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MIN_OS</sparkle:minimumSystemVersion>
      <description sparkle:format="markdown"><![CDATA[$NOTES_TEXT]]></description>
      <enclosure url="$URL" length="$LENGTH" type="application/octet-stream" sparkle:edSignature="$SIGNATURE"/>
    </item>
  </channel>
</rss>
XML
xmllint --noout "$OUT"
echo "Wrote $OUT (PurePlay $VERSION, build $BUILD)"
