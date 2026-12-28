#!/bin/bash
# Builds Photery.app in this folder.   ./build.sh            build
#                                    ./build.sh --install  build and copy to /Applications
set -euo pipefail
cd "$(dirname "$0")"
if ! xcrun --find swift >/dev/null 2>&1; then echo "Install Apple's developer tools first: xcode-select --install"; exit 1; fi

swift build -c release --product Photery

if [ ! -f Resources/AppIcon.icns ]; then
  work=$(mktemp -d)
  swift scripts/make-icon.swift "$work/AppIcon.iconset"
  iconutil -c icns "$work/AppIcon.iconset" -o Resources/AppIcon.icns
  rm -r "$work"
fi

app="${PHOTERY_APP:-Photery.app}"        # PHOTERY_APP builds a copy somewhere else, for testing
mkdir -p "$(dirname "$app")"
full="$(cd "$(dirname "$app")" && pwd)/$(basename "$app")"
if pgrep -xf "$full/Contents/MacOS/Photery" >/dev/null; then echo "Photery is open. Quit it (⌘Q), then run this again."; exit 1; fi
rm -rf "$app/Contents"                   # the folder itself stays, so that icons in the Dock and aliases still lead to it
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/Photery "$app/Contents/MacOS/Photery"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cp -R Resources/Fonts "$app/Contents/Resources/Fonts"
cp -R Resources/Models "$app/Contents/Resources/Models"
cp Resources/Credits.html "$app/Contents/Resources/"
cp Resources/Info.plist "$app/Contents/Info.plist"
if [ -n "${PHOTERY_ID:-}" ]; then plutil -replace CFBundleIdentifier -string "$PHOTERY_ID" "$app/Contents/Info.plist"; fi
codesign --force --sign - "$app" 2>/dev/null

if [ "${1:-}" = "--install" ]; then
  rm -rf /Applications/Photery.app
  cp -R "$app" /Applications/
  echo "Installed /Applications/Photery.app"
else
  echo "Built $app"
fi
