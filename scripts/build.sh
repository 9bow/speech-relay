#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

bin="$(swift build -c release "$@" --show-bin-path)"
buildRoot="$(dirname "$(dirname "$bin")")"
if [[ ! -f "$buildRoot/checkouts/speech-swift/Sources/CosyVoiceTTS/LLM.swift" ]]; then
    swift package --disable-keychain --disable-netrc --scratch-path "$buildRoot" resolve
fi
overlay="$(bash scripts/cosy/overlay.sh "$buildRoot")"
swift build --disable-keychain --disable-netrc -c release --product SpeechRelay "$@" \
    -Xswiftc -DCOSY_STREAM -Xswiftc -vfsoverlay -Xswiftc "$overlay"
app="dist/Speech Relay.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp "$bin/SpeechRelay" "$contents/MacOS/"
cp Resources/Info.plist "$contents/"
cp Resources/BrowserCheck.html "$contents/Resources/"
cp -R Resources/*.lproj "$contents/Resources/"
# Remove the obsolete helper from incremental app builds.
rm -f "$contents/Resources/CosyVoice.py"
resources="$contents/Resources"
mkdir -p "$resources/Guide" "$resources/mlx-swift_Cmlx.bundle"
cp docs/guide/index.html docs/guide/*.png "$resources/Guide/"

# SwiftPM's command line build does not compile the MLX Metal shaders.
# Keep them in a resource bundle so every file is covered by the app signature.
metal="$buildRoot/checkouts/mlx-swift/Source/Cmlx/mlx-generated/metal"
find "$metal" -type f -name '*.metal' -print0 | xargs -0 xcrun -sdk macosx metal \
    -mmacosx-version-min=26.0 -fmodules-cache-path="$buildRoot/MetalCache" -I "$metal" \
    -o "$resources/mlx-swift_Cmlx.bundle/default.metallib"
test -s "$resources/mlx-swift_Cmlx.bundle/default.metallib"
ost="$bin/OST_OSTCore.bundle"
# SwiftPM checks this file out read-only. Allow a subsequent build in the same dist folder.
install -m 0644 "$ost/ModelCatalog.json" "$resources/ModelCatalog.json"
cat Resources/ThirdPartyNotices.txt "$buildRoot/checkouts/speech-swift/LICENSE" "$buildRoot/checkouts/OST/LICENSE" \
    "$ost/ThirdPartyNotices.txt" "$ost/NVIDIA-Open-Model.txt" > "$resources/ThirdPartyNotices.txt"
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
