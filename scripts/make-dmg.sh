#!/bin/bash
# Swoop-<version>.dmg in build/: the release build (SWOOP_RELEASE=1), with an Applications link to drag it onto.
# Stops if the app still contains a path from this Mac (the builder's home folder) anywhere inside it.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
SWOOP_RELEASE=1 ./build.sh
APP=build/release/Swoop.app
if grep -rqa -- "$HOME" "$APP"; then
  echo "The app contains a path from this Mac ($HOME). Not packaging it." >&2
  grep -rla -- "$HOME" "$APP" >&2
  exit 1
fi
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/Swoop.app"
ln -s /Applications "$STAGE/Applications"
DMG="build/Swoop-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "Swoop" -srcfolder "$STAGE" -ov -format UDZO -quiet "$DMG"
rm -rf "$STAGE"
echo "Made $DMG ($(du -h "$DMG" | cut -f1))"
