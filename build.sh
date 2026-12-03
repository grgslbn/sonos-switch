#!/bin/zsh
# Builds "Sonos Switch.app" next to this script.
set -e
cd "${0:A:h}"
app="Sonos Switch.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" Sources/*.swift -o "$app/Contents/MacOS/SonosSwitch"
codesign --force --sign - "$app"
echo "Built $app"
