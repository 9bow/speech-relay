#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

swift build --disable-keychain --disable-netrc -c release --product SpeechRelay "$@"
bin="$(swift build -c release "$@" --show-bin-path)"
app="dist/Speech Relay.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp "$bin/SpeechRelay" "$contents/MacOS/"
cp Resources/Info.plist "$contents/"
cp Resources/BrowserCheck.html "$contents/Resources/"
cp Resources/ThirdPartyNotices.txt "$contents/Resources/"
scripts/build-driver.sh
version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
cp "dist/SpeechRelay-Mic-$version-macos-arm64.pkg" "$contents/Resources/SpeechRelay-Mic.pkg"
scripts/prepare-phonon.sh "$contents/Resources/Phonon"
plutil -lint "$contents/Info.plist"

icons=".build/AppIcon.iconset"
mkdir -p "$icons"
swift -e 'import AppKit
let icon = NSImage(contentsOfFile: "Resources/AppIcon.svg")!
let image = NSBitmapImageRep(data: icon.tiffRepresentation!)!
try image.representation(using: .png, properties: [:])!.write(to: URL(filePath: ".build/icon.png"))'
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" .build/icon.png --out "$icons/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" .build/icon.png --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$contents/Resources/AppIcon.icns"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
printf 'Built %s/%s\n' "$PWD" "$app"
