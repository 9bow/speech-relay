#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="dist/Speech Relay Receiver.app"
mkdir -p "$app/Contents/MacOS"
swiftc -parse-as-library -swift-version 6 -O -warnings-as-errors Tools/Receiver.swift -o "$app/Contents/MacOS/Receiver"
cp Tools/Receiver.plist "$app/Contents/Info.plist"
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
plutil -insert CFBundleShortVersionString -string "$version" "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
printf 'Built %s/%s\n' "$PWD" "$app"
