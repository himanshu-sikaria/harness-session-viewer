#!/usr/bin/env bash
# Builds "build/Loose Ends.app", signed for this Mac only.
#   scripts/build.sh         build
#   scripts/build.sh --run   build, then open it
set -euo pipefail
cd "$(dirname "$0")/.."
APP="build/Loose Ends.app"
swift build -c release --product LooseEnds

# The helper is built only when it changed: macOS ties your permission to this exact build of it.
HELPER="build/helper/Loose Ends Projects.app"
MARK=$(cat Sources/ProjectHelper/main.swift Resources/Helper-Info.plist | shasum -a 256 | cut -d' ' -f1)
if [ ! -d "$HELPER" ] || [ "$(cat build/helper/mark 2>/dev/null)" != "$MARK" ]; then
  rm -rf "$HELPER"
  mkdir -p "$HELPER/Contents/MacOS" "$HELPER/Contents/Resources"
  swiftc -swift-version 5 -O -target "$(uname -m)-apple-macos14.0" -o "$HELPER/Contents/MacOS/LooseEndsProjects" Sources/ProjectHelper/main.swift
  cp Resources/Helper-Info.plist "$HELPER/Contents/Info.plist"
  cp Resources/AppIcon.icns "$HELPER/Contents/Resources/AppIcon.icns"
  codesign --force --options runtime --sign - "$HELPER"
  echo "$MARK" > build/helper/mark
  echo "Built a new helper. macOS will ask for its permission again."
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"
cp -R "$HELPER" "$APP/Contents/Helpers/"
cp "$(swift build -c release --show-bin-path)/LooseEnds" "$APP/Contents/MacOS/LooseEnds"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Web "$APP/Contents/Resources/Web"
codesign --force --options runtime --sign - "$APP"
echo "Built $APP"
if [ "${1:-}" = "--run" ]; then open "$APP"; fi
