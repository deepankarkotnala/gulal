#!/bin/bash
# Builds Gulal.app in this folder.   ./build.sh            build
#                                    ./build.sh --install  build and copy to /Applications
set -euo pipefail
cd "$(dirname "$0")"
if ! xcrun --find swift >/dev/null 2>&1; then echo "Install Apple's developer tools first: xcode-select --install"; exit 1; fi

swift build -c release --product Gulal

if [ ! -f Resources/AppIcon.icns ]; then
  work=$(mktemp -d)
  swift scripts/make-icon.swift "$work/AppIcon.iconset"
  iconutil -c icns "$work/AppIcon.iconset" -o Resources/AppIcon.icns
  rm -r "$work"
fi

app="${GULAL_APP:-Gulal.app}"        # GULAL_APP builds a copy somewhere else, for testing
mkdir -p "$(dirname "$app")"
full="$(cd "$(dirname "$app")" && pwd)/$(basename "$app")"
if pgrep -xf "$full/Contents/MacOS/Gulal" >/dev/null; then echo "Gulal is open. Quit it (⌘Q), then run this again."; exit 1; fi
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/Gulal "$app/Contents/MacOS/Gulal"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp -R Resources/Fonts "$app/Contents/Resources/Fonts"
cp -R Resources/Models "$app/Contents/Resources/Models"
cp Resources/Info.plist "$app/Contents/Info.plist"
if [ -n "${GULAL_ID:-}" ]; then plutil -replace CFBundleIdentifier -string "$GULAL_ID" "$app/Contents/Info.plist"; fi
codesign --force --sign - "$app" 2>/dev/null

if [ "${1:-}" = "--install" ]; then
  rm -rf /Applications/Gulal.app
  cp -R "$app" /Applications/
  echo "Installed /Applications/Gulal.app"
else
  echo "Built $app"
fi
