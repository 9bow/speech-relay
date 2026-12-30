#!/bin/bash
# Expose token progress in the compiler's view only. Leave the SwiftPM checkout intact.
set -euo pipefail
cd "$(dirname "$0")"
sourceFile="$1/checkouts/speech-swift/Sources/CosyVoiceTTS/LLM.swift"
grep -Fq 'maxTokens: Int = 4096' "$sourceFile"
grep -Fq 'generatedTokens.append(currentToken)' "$sourceFile"
digest="$(cat "$sourceFile" Incremental.swift overlay.sh | shasum -a 256 | cut -d' ' -f1)"
out="$1/cosy-stream/$digest"
if [[ -s "$out/files.json" ]]; then
    printf '%s\n' "$out/files.json"
    exit 0
fi
mkdir -p "$out"
sed -e 's/maxTokens: Int = 4096/maxTokens: Int = 4096, progress: ([Int32]) throws -> Void/' \
    -e '/maxTokens: Int = 4096/{n;s/) -> \[Int32\]/) rethrows -> [Int32]/;}' \
    -e '/generatedTokens.append(currentToken)/a\
            try progress(generatedTokens)
' "$sourceFile" > "$out/LLM.swift"
cat Incremental.swift >> "$out/LLM.swift"
plutil -create xml1 "$out/tmp.json"
plutil -insert version -integer 0 "$out/tmp.json"
plutil -insert roots -json '[{"type":"file"}]' "$out/tmp.json"
plutil -insert roots.0.name -string "$sourceFile" "$out/tmp.json"
plutil -insert roots.0.external-contents -string "$out/LLM.swift" "$out/tmp.json"
plutil -convert json -o "$out/files.json" "$out/tmp.json"
printf '%s\n' "$out/files.json"
