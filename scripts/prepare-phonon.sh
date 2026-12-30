#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Fetch at build time only. Each file must match the reviewed Core ML conversion.
revision=c2e998e269e4d4b51f74061faddb8450cd8f9a9a
base="https://huggingface.co/FluidInference/pocket-tts-coreml/resolve/$revision/phonon/phonon-31m-en"
manifest="$PWD/scripts/phonon.sha256"
mkdir -p "$1"
cd "$1"
while read -r hash file; do
    if [[ -f "$file" ]] && echo "$hash  $file" | shasum -a 256 -c -s; then
        continue
    fi
    mkdir -p "$(dirname "$file")"
    partial="$(mktemp "$file.XXXXXX")"
    trap 'rm -f "$partial"' EXIT
    curl --proto '=https' --fail --silent --show-error --location --retry 3 \
        --connect-timeout 15 --max-time 180 "$base/$file" -o "$partial"
    echo "$hash  $partial" | shasum -a 256 -c
    chmod 644 "$partial"
    mv "$partial" "$file"
    trap - EXIT
done < "$manifest"
shasum -a 256 -c "$manifest"
