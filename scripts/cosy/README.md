# CosyVoice incremental build

Use `scripts/build.sh` for the app. The pinned speech-swift revision returns a complete utterance from its stream API. The build script uses a Swift compiler file overlay to add a throwing token callback to the LLM and append Incremental.swift inside CosyVoiceTTS. It leaves the dependency checkout and model files unchanged. When updating speech-swift, review the callback placement, prompt alignment, 25 Hz token rate and 24 kHz vocoder before updating the overlay.

Plain `swift build` and `swift test` use the original package API. To test the app path with the standard SwiftPM scratch directory, run the following after resolving dependencies.

```sh
overlay="$(bash scripts/cosy/overlay.sh "$PWD/.build")"
swift test -c release -Xswiftc -DCOSY_STREAM -Xswiftc -vfsoverlay -Xswiftc "$overlay"
```

The optional `incrementalEnglishClone` test needs a test runner with the MLX Metal library, the installed on-device Korean Speech pack, `RELAY_COSY_ROOT` pointing to the parent of the verified CosyVoice3-MLX-v2 directory and `RELAY_COSY_KOREAN_WAV` pointing to a synthetic Korean reference. It uses no microphone.

Only personal Korean references with English output use the incremental path. Sentences over 25 words retain the model's long-form handling. Four flow steps and a sliding 44-token window reduce startup latency at the expense of additional rendering work. Check both time to first audio and buffer starvation when tuning the window.
