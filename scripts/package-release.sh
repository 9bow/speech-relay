#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

version="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
if [[ -n "${RELEASE_TAG:-}" && "$RELEASE_TAG" != "v$version" ]]; then
    echo "Expected v$version, got $RELEASE_TAG" >&2
    exit 1
fi

scripts/build.sh "$@"
scripts/build-receiver.sh "$@"
stage="$(mktemp -d /private/tmp/speech-relay-package.XXXXXXXX)"
trap 'rm -rf "$stage"' EXIT
cd dist

package_bundle() {
    local app="$1" name="$2-$version-macos-arm64.zip"
    local info="$app/Contents/Info.plist" executable key
    executable="$(plutil -extract CFBundleExecutable raw "$info")"
    for key in NSMicrophoneUsageDescription NSAudioCaptureUsageDescription; do
        test -n "$(plutil -extract "$key" raw "$info")"
    done
    test "$(plutil -extract CFBundleShortVersionString raw "$info")" = "$version"
    test "$(lipo -archs "$app/Contents/MacOS/$executable")" = arm64
    codesign --verify --strict "$app"

    # Only package the signed files, never sessions, examples or Finder metadata.
    shift 2
    COPYFILE_DISABLE=1 /usr/bin/zip -q "$stage/$name" "$info" \
        "$app/Contents/MacOS/$executable" "$app/Contents/_CodeSignature/CodeResources" "$@"
    unzip -tq "$stage/$name"
    unzip -q "$stage/$name" -d "$stage/check"
    test -x "$stage/check/$app/Contents/MacOS/$executable"
    codesign --verify --strict "$stage/check/$app"
    mv "$stage/$name" "$name"
    shasum -a 256 "$name" > "$name.sha256"
    shasum -a 256 -c "$name.sha256"
}

test -n "$(plutil -extract NSSpeechRecognitionUsageDescription raw 'Speech Relay.app/Contents/Info.plist')"
resources='Speech Relay.app/Contents/Resources'
phonon=()
while read -r hash file; do
    phonon+=("$resources/Phonon/$file")
done < ../scripts/phonon.sha256
package_bundle 'Speech Relay.app' SpeechRelay 'Speech Relay.app/Contents/Resources/AppIcon.icns' \
    "$resources/en.lproj/Localizable.strings" "$resources/ja.lproj/Localizable.strings" "$resources/zh-Hans.lproj/Localizable.strings" "$resources/ModelCatalog.json" "$resources/mlx-swift_Cmlx.bundle/default.metallib" \
    "$resources/Guide/index.html" "$resources/Guide/"*.png \
    "$resources/BrowserCheck.html" "$resources/ThirdPartyNotices.txt" "$resources/SpeechRelay-Mic.pkg" "${phonon[@]}"
cmp "$stage/check/$resources/SpeechRelay-Mic.pkg" "SpeechRelay-Mic-$version-macos-arm64.pkg"
cmp "$stage/check/$resources/mlx-swift_Cmlx.bundle/default.metallib" "$resources/mlx-swift_Cmlx.bundle/default.metallib"
cmp "$stage/check/$resources/ModelCatalog.json" "$resources/ModelCatalog.json"
cmp "$stage/check/$resources/Guide/index.html" ../docs/guide/index.html
for image in ../docs/guide/*.png; do
    cmp "$stage/check/$resources/Guide/${image##*/}" "$image"
done
package_bundle 'Speech Relay Receiver.app' SpeechRelay-Receiver

# The kit includes the exact three individual assets and an isolated web-only directory.
kit="SpeechRelay-Chrome-Check-v$version"
mkdir -p "$stage/$kit/web"
cp ../docs/BrowserCheck.md "$stage/$kit/README.md"
cp -R "$stage/check/$resources/Guide" "$stage/$kit/"
cp "$resources/BrowserCheck.html" "$stage/$kit/web/PackagedCheck.html"
sed '/^<\/html>$/d' "$resources/BrowserCheck.html" > "$stage/$kit/web/BrowserCheck.html"
cat ../scripts/replay-check.html >> "$stage/$kit/web/BrowserCheck.html"
for file in "SpeechRelay-$version-macos-arm64.zip" "SpeechRelay-Receiver-$version-macos-arm64.zip" \
            "SpeechRelay-Mic-$version-macos-arm64.pkg"; do
    cp "$file" "$file.sha256" "$stage/$kit/"
done
(cd "$stage/$kit" && shasum -a 256 -c ./*.sha256)
(cd "$stage" && COPYFILE_DISABLE=1 /usr/bin/zip -q -0 "$kit.zip" "$kit/"*.* "$kit/web/"*.html "$kit/Guide/"*)
unzip -tq "$stage/$kit.zip"
mv "$stage/$kit.zip" .
shasum -a 256 "$kit.zip" > "$kit.zip.sha256"
shasum -a 256 -c "$kit.zip.sha256"
