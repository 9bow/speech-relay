#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
build="$(plutil -extract CFBundleVersion raw Resources/Info.plist)"
stage="$(mktemp -d /private/tmp/speech-relay-driver.XXXXXXXX)"
trap 'rm -rf "$stage"' EXIT
driver="$stage/root/SpeechRelay.driver"
info="$driver/Contents/Info.plist"
mkdir -p "$driver/Contents/MacOS" dist
cp Driver/Info.plist "$info"
plutil -insert CFBundleShortVersionString -string "$version" "$info"
plutil -insert CFBundleVersion -string "$build" "$info"
plutil -lint "$info"
flags=(-arch arm64 -mmacosx-version-min=26.0 -std=c11 -Wall -Wextra -Werror -O2 -framework CoreAudio -framework CoreFoundation)
xcrun clang "${flags[@]}" -Wno-unused-parameter -fvisibility=hidden -bundle Driver/SpeechRelay.c -o "$driver/Contents/MacOS/SpeechRelay"
codesign --force --sign - --timestamp=none "$driver"
codesign --verify --strict "$driver"

# Exercise the actual signed bundle in a private host. No system installation or microphone access.
xcrun clang "${flags[@]}" Tests/DriverTests.c -o "$stage/test"
"$stage/test" "$driver"

package="SpeechRelay-Mic-$version-macos-arm64.pkg"
pkgbuild --root "$stage/root" --ownership recommended --identifier app.speechrelay.driver \
    --version "$version" --install-location /Library/Audio/Plug-Ins/HAL "$stage/$package"
pkgutil --expand-full "$stage/$package" "$stage/verify"
codesign --verify --strict "$stage/verify/Payload/SpeechRelay.driver"
mv "$stage/$package" "dist/$package"
cd dist
shasum -a 256 "$package" > "$package.sha256"
shasum -a 256 -c "$package.sha256"
