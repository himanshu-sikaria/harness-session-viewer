#!/usr/bin/env bash
# Builds "build/Loose Ends.app", signed for this Mac only.
#   scripts/build.sh         build
#   scripts/build.sh --run   build, then open it
set -euo pipefail
cd "$(dirname "$0")/.."
APP="build/Loose Ends.app"
swift build -c release --product LooseEnds
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/LooseEnds" "$APP/Contents/MacOS/LooseEnds"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Web "$APP/Contents/Resources/Web"
codesign --force --options runtime --sign - "$APP"
echo "Built $APP"
if [ "${1:-}" = "--run" ]; then open "$APP"; fi
