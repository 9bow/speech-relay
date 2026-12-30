# On-device English voices in Speech Relay 0.2.0

For Korean to English meetings, we wanted clear intonation, quick replies and continuous playback on an M1 Mac. We chose [Gradium Phonon 31M](https://huggingface.co/gradium/phonon-31m-en) with three preset voices. In our listening checks, Zoey made questions and changes of emphasis easier to follow than Samantha. This is a listening preference. Apple produced the first buffer faster and remains available in Settings.

## What we measured

We ran release builds on a 16 GB M1 Mac mini with macOS 26.6.2. We warmed up each voice once, then synthesized the same eight English prompts three times each. They included a greeting, a request, a date and budget, a long sentence, a short reply, a question, a version number and a sound check. The first buffer is timed from the synthesis request to the first block returned to the app, after silence handling. The onset column measures the remaining audio before the first sample above -40 dBFS. Both columns report medians. Real-time factor is total synthesis time divided by total audio duration.

| Voice | First buffer | 95th percentile | Onset in audio | Real-time factor |
| --- | ---: | ---: | ---: | ---: |
| Apple Samantha | 14.7 ms | 18.3 ms | 5.6 ms | 0.013 |
| Phonon Zoey | 31.2 ms | 34.2 ms | 34.8 ms | 0.102 |
| Phonon Easton | 30.1 ms | 31.9 ms | 36.6 ms | 0.105 |
| Phonon Maeve | 28.8 ms | 32.9 ms | 33.6 ms | 0.099 |

Phonon setup and the discarded warm-up phrase took 0.45 to 0.53 seconds in these runs. The app performs that work before opening the microphone. Each subsequent phrase uses the same loaded model. The table excludes recognition, translation, playback and network time.

We also tried 24 additional prompts per Phonon voice, including "I don't agree", "It went from 12 to 20, not 21" and a long two-sentence request. None of the 144 Phonon outputs clipped. We ran local English speech recognition on the first take of each prompt. Short answers, negative expressions and the time and amount in the budget example came through. The recognizer rendered "Costs" as "Cost" twice. Transcription alone cannot establish naturalness or distinguish a synthesis error from a recognition error.

## Other candidates

- [CosyVoice](https://github.com/QwenAudio/CosyVoice) reports streaming latency as low as 150 ms. We tried the [MLX 4-bit CosyVoice 3 conversion](https://huggingface.co/mlx-community/Fun-CosyVoice3-0.5B-2512-4bit) with mlx-audio-plus 0.1.8, 25-token chunks, and an already prepared synthetic English reference and transcript. On this Mac the first raw chunk took 2.63 to 2.79 seconds over four warm requests. All four took longer to synthesize than their audio duration. The short "Thank you" sample was nearly silent. This result applies to this conversion, implementation and reference.
- [Paradee 8M](https://huggingface.co/FluidInference/paradee-8m-coreml) with the int8 CPU model and af_heart produced the whole utterance in one buffer in our test. Median time to that buffer was 56 ms on the eight-prompt set. Median leading silence was 307 ms. The first raw Phonon Zoey frame arrived in 19 ms with 176 ms of leading silence before trimming. We preferred Phonon's phrasing and ability to start playing before a long sentence finishes.
- We reviewed the model cards for [Kokoro 82M](https://huggingface.co/FluidInference/kokoro-82m-coreml) and [Supertonic 3](https://huggingface.co/FluidInference/supertonic-3-coreml). We have no local timings for those models.

## Implementation and verification

[FluidAudio 0.18.8](https://github.com/FluidInference/FluidAudio/blob/v0.18.8/Documentation/TTS/PocketTTS.md) streams mono audio in 80 ms frames. We use CPU inference because the Neural Engine path raised an uncaught Core ML validation exception on our M1. The app keeps up to 30 ms before the first active sample. It retains the first and last quiet frames of long interior pauses and one quiet frame at the end. Long pauses otherwise caused early stops in a local recognition test.

The [build script](../scripts/prepare-phonon.sh) verifies 17 files from the [Phonon subdirectory](https://huggingface.co/FluidInference/pocket-tts-coreml/blob/c2e998e269e4d4b51f74061faddb8450cd8f9a9a/phonon/phonon-31m-en/README.md). The app loads these resources locally. The preset voices need no user recording or reference clip. The archive includes the license and [third-party notices](../Resources/ThirdPartyNotices.txt).

Run the [pack and integration tests](../README.md#verification) to check the installed build. For a listening comparison, open Settings with the meeting microphone off. For a delivery check, send the Korean example through Speech Relay Mic and play back the [browser test](../README.md#compare-browser-input-without-joining-a-call).

In a local Chrome 159 WebRTC loopback test with browser processing disabled, all three received recordings transcribed as "Hello, let's start the meeting today." The app took 62 ms for Zoey, 73 ms for Easton and 69 ms for Maeve from final Korean text to the first queued English buffer, one run each. The same Mac had no physical default input. With browser processing on, the app saw no reader and the browser recording contained no intelligible speech. A remote call, Dia and a live Bluetooth microphone remain separate checks.
