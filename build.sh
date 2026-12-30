#!/bin/bash
# Build Swoop.app: release build + bundle + a signature that keeps the same identity across rebuilds,
# so macOS keeps the permissions you granted (and the Keychain its "Always Allow").
# SWOOP_RELEASE=1 (used by scripts/make-dmg.sh) builds the copy people download: no paths from this Mac inside it,
# no source-folder stamp (it updates from GitHub releases instead), an ad-hoc signature, no link in ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"
RELEASE="${SWOOP_RELEASE:-0}"

if [ "$RELEASE" = "1" ]; then
  # Short file names in messages (Swoop/File.swift, not the full path), and a scratch folder of its own.
  swift build -c release --product Swoop --scratch-path .build-release \
    -Xswiftc -enable-upcoming-feature -Xswiftc ConciseMagicFile
  BIN=.build-release/release/Swoop
else
  swift build -c release --product Swoop
  BIN=.build/release/Swoop
fi

APP=build/Swoop.app
[ "$RELEASE" = "1" ] && APP=build/release/Swoop.app   # never replaces the copy you run
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Swoop"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [ "$RELEASE" = "1" ]; then
  # Debug symbols name the folders it was built in: strip them.
  strip -S -x "$APP/Contents/MacOS/Swoop"
  /usr/libexec/PlistBuddy -c "Add :SwoopBuilt string $(date -u +%Y-%m-%dT%H:%M:%SZ)" "$APP/Contents/Info.plist"
else
  # Where this build came from, for the Console's "Check for updates" (git fetch + fast-forward + rebuild).
  COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
  git diff --quiet HEAD 2>/dev/null || COMMIT="$COMMIT+"
  /usr/libexec/PlistBuddy -c "Add :SwoopSourceDir string $PWD" -c "Add :SwoopCommit string $COMMIT" \
    -c "Add :SwoopBuilt string $(date -u +%Y-%m-%dT%H:%M:%SZ)" "$APP/Contents/Info.plist"
fi
# The app icon (drawn by `Swoop --app-icon Resources twist:eyes`).
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Signed with a local certificate when there is one ("Swoop Local Code Signing", see AGENTS.md), else ad-hoc with a
# designated requirement on the identifier. Either way macOS permissions survive rebuilds. Releases are always ad-hoc.
IDENTITY="Swoop Local Code Signing"
if [ "$RELEASE" != "1" ] && security find-identity -v -p codesigning 2>/dev/null | grep -q "\"$IDENTITY\""; then
  codesign --force --sign "$IDENTITY" --identifier dev.swoop.agent "$APP"
else
  codesign --force --sign - --identifier dev.swoop.agent \
    -r='designated => identifier "dev.swoop.agent"' "$APP"
fi

if [ "$RELEASE" != "1" ]; then
  # In Applications (Launchpad, Spotlight) as a link to this build, so it is always the latest one.
  mkdir -p "$HOME/Applications"
  [ -e "$HOME/Applications/Swoop.app" ] || ln -s "$PWD/$APP" "$HOME/Applications/Swoop.app"
fi

echo "Built $APP"
echo "Run:  open $APP"
