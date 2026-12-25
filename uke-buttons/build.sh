#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
APP=build/UKEButtons.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Low-footprint background daemon: CoreFoundation + CoreAudio only.
# CoreGraphics is loaded lazily with dlopen only when requesting Screen Recording permission.
clang -O2 -Wall -Wextra -arch arm64 -mmacosx-version-min=14.0 \
  -framework CoreFoundation -framework CoreAudio \
  -o "$APP/Contents/MacOS/UKEButtonsDaemon" UKEButtonsDaemon.m

# On-demand usage window (AppKit, LSUIElement: no Dock icon, quits when its window closes).
clang -O2 -Wall -Wextra -arch arm64 -mmacosx-version-min=14.0 -fobjc-arc \
  -framework Cocoa \
  -o "$APP/Contents/MacOS/UKEButtons" UKEButtonsGUI.m

codesign --force --sign - "$APP"
echo "built $APP"