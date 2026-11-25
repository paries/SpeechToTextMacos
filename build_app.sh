#!/bin/zsh
# Builds SpeechToText.app (a bundle is required so macOS can show the microphone prompt).
set -euo pipefail
cd "$(dirname "$0")"

CONFIG="${1:-release}"
swift build -c "$CONFIG"

APP="build/SpeechToText.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c "$CONFIG" --show-bin-path)/SpeechToText" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
# Default word filter, copied to ~/Library/Application Support/SpeechToText on first launch.
cp Resources/filtered-words.txt "$APP/Contents/Resources/"
codesign --force --sign - --entitlements Resources/SpeechToText.entitlements "$APP"

echo "Built $APP"
echo "Run with: open $APP"
