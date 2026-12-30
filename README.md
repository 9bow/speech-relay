# Speech Relay

**English** | [한국어](README.ko.md) | [日本語](README.ja.md) | [简体中文](README.zh-Hans.md)

A one-way, on-device interpreter for meetings on Apple Silicon Macs running macOS 26 or later. The default pair is Korean to US English. The app also offers Japanese, Mandarin (China), Spanish, French and German, subject to the speech, translation and voice assets on the Mac.

<img src="docs/screenshots/en-main.png" alt="Speech Relay with Korean input and English output" width="668">

## Try it

Download the main ZIP and matching SHA-256 file from [Releases](https://github.com/9bow/speech-relay/releases). Check the archive in its download directory with `shasum -a 256 -c SpeechRelay-0.5.2-macos-arm64.zip.sha256`. Unzip it and open **Speech Relay.app**. The ZIP includes the optional Speech Relay Mic installer. You can also download the matching PKG and its checksum separately. The installer is unsigned. The app uses an ad hoc signature and is not notarized. Stop if macOS blocks installation.

To change the interface, choose **Settings > App language** and press **Save**. The input and output languages are independent of this choice.

Open **Settings > User guide** or **Meeting setup > View guide** for the illustrated Korean guide. It works offline. [Read the illustrated steps on GitHub](docs/guide/README.md).

To compare models without installing the app, download the [v0.4.0 audio examples](https://github.com/9bow/speech-relay/releases/download/v0.4.0/SpeechRelay-Model-Examples-v0.4.0.zip) and [SHA-256 file](https://github.com/9bow/speech-relay/releases/download/v0.4.0/SpeechRelay-Model-Examples-v0.4.0.zip.sha256). Extract the whole ZIP and open `Models-v0.4.0/index.html` in a browser.

Build from source with Xcode 26.4 or newer, the macOS SDK and the Metal toolchain (`xcodebuild -downloadComponent MetalToolchain` if missing). The first build needs network access for the pinned Swift packages and the Phonon model files. The build compiles MLX shaders, verifies each [Phonon checksum](scripts/phonon.sha256) and bundles the files in the signed app. No API key, model account or Python installation is needed.

```sh
./scripts/build.sh
open "dist/Speech Relay.app"
```

The script builds a locally signed app with a microphone usage description. Use the app bundle for microphone access. The local signature is ad hoc and the app is not notarized.

Click **Preview sample** to try the selected language pair without microphone access. Speech Relay synthesizes a source sentence, feeds that audio into the live recognizer at microphone speed and plays the translated result through the Mac's default physical output. This preview does not test the meeting connection. Select physical headphones or speakers as the Mac's output if preview is unavailable.

To evaluate your own voice without a virtual audio device, select a microphone and click **Test my voice**. Speak one sentence and pause, or click **Done speaking**. The app closes the microphone on the first confirmed sentence or when you finish manually, then plays the translation locally. **Stop** cancels playback and saves any partial recording if enabled. Use **Start interpreting** for continuous meeting translation.

If the app is waiting for microphone access and there is no prompt, press **Stop** and check **System Settings > Privacy & Security > Microphone** for Speech Relay. A late response cannot start a stopped session. [macOS remembers the microphone decision](https://developer.apple.com/documentation/avfoundation/avcapturedevice/requestaccess(for:completionhandler:)). Preview sample and Send sample do not request physical microphone access.

macOS may need to download language assets on first use. Use **Install translation pack** if prompted, then start again. The three Phonon voices come with the release. Apple voice availability depends on the voices installed in System Settings. Prepare the pair before joining a call.

## Choose recognition and translation models

Select the language pair in the main window. Open **Settings > Models** while idle, pick each stage independently and press **Save**. The app remembers recognition and keywords by input language, translation by direction and voice by output language. Try **Preview sample** before a meeting.

To repeat the first three audio examples on your Mac, select Korean to English. Match the models shown for each example, choose **Phonon 31M > Zoey (US)** in **Voice**, save and click **Preview sample**. Compare the translation and the time from transcript confirmation to the first queued audio buffer.

<img src="docs/screenshots/en-models.png" alt="Apple Speech and Apple Translate selected in Models" width="520">

| Stage | Choices | Use |
| --- | --- | --- |
| Speech | Apple Speech (default), [Apple Dictation](https://developer.apple.com/documentation/speech/dictationtranscriber) | Start with Speech for Korean sentence boundaries. Use Dictation for vocabulary hints where available. |
| Speech | Qwen3 ASR 0.6B 4-bit or 6-bit | Optional MLX models with hints on final recognition. |
| Translation | Apple low latency (default), Apple high fidelity preferred | [High fidelity](https://developer.apple.com/documentation/translation/translationsession/configuration/init%28source%3Atarget%3Apreferredstrategy%3A%29) requires macOS 26.4+. Apple may fall back to low latency. |
| Translation | Qwen3 0.6B or 1.7B, both 4-bit | Experimental local translation. Check names, numbers and meaning before relying on it. |

- MLX recognition supports Korean, US English, Japanese and Simplified Chinese. MLX translation needs both languages in that list. Mix Apple and MLX as needed.
- **Download** for an MLX model shows its size, repository and license. After confirmation the app retrieves only the selected revision from Hugging Face. It verifies the file sizes and SHA-256 checksums and rechecks the files before loading. Stop with **Cancel** and retry to reuse downloaded data. **Open folder** reveals the installation under `~/Library/Application Support/Speech Relay/Models`. **Delete...** removes the selected revision. Download and deletion take effect independently of saving the selection. macOS manages Apple assets separately.
- In **Keywords**, enter one name or phrase per line. The first 100 unique terms in 4,000 characters are kept, ignoring case and duplicate whitespace. The list stays in local preferences until cleared and saved. Apple Dictation uses [contextual strings](https://developer.apple.com/documentation/speech/analysiscontext/contextualstrings). Qwen3 uses the list for final recognition. Apple Speech ignores it. Hints do not force a replacement or prescribe a translation.

## Choose a voice and review recordings

Apple is the default voice engine for all languages. Saved voice selections take precedence. For English output, **Phonon 31M** also offers Zoey (US), Easton (US) and Maeve (UK) offline. See [voice comparison and latency measurements](docs/TTS.md).

**CosyVoice 3 (experimental)** uses [speech-swift](https://github.com/soniqo/speech-swift) inside the app. Confirm the optional download of [8-bit MLX weights and tokenizer](https://huggingface.co/aufklarer/CosyVoice3-0.5B-MLX-8bit-full) and the [Core ML speaker encoder](https://huggingface.co/aufklarer/CamPlusPlus-Speaker-CoreML), about 1.62 GB total. No separate runtime is installed. Files are verified with SHA-256 and synthesis runs offline. The download shows the current file and how many files have passed verification. Retry checks completed files before downloading missing or damaged files. Downloads persist if you cancel settings. The new folder is `~/Library/Application Support/Speech Relay/CosyVoice3-MLX-v2`. Earlier experimental installations are left untouched.

<img src="docs/screenshots/en-voice.png" alt="CosyVoice 3 with My voice selected and controls for recording or choosing a WAV" width="520">

Choose Zoey, Easton or Maeve to use a locally generated Phonon reference. For **My voice**, choose **Record...** to record with the physical microphone selected in the main window. Read the prompt in your input language for 3-30 seconds. Recording stops automatically at 30 seconds. Use **Play recording** to review the take with the virtual microphone off, then **Save and use WAV...** to save and select it. Cancel before saving to discard the take. The WAV remains on disk even if you later cancel settings. You can also use **Choose recording...** to choose an existing clean 3-30 second mono or stereo WAV of yourself speaking alone. Keep the file in place. Match the input language to the reference. The personal voice path uses the installed Apple Speech language pack to transcribe it locally and stops if no transcript is available. Saving stores its path per output language. Saving a different voice clears the path for that language. The app generates each utterance in full before playback. With Korean input and English output, personal voices use an English pronunciation instruction. Check the preview for voice similarity, missed or extra words, pronunciation and delay before a call. On slower Macs, continuous speech can exceed the queue limit.

1. Set the output language. Open **Settings** with the gear button or Command+, while idle. Choose **Voice**.
2. With the meeting microphone off, choose an engine, select a voice and press **Preview**. Switch engines to compare selections before saving. The preview speaks a fixed sentence directly through the Mac's physical output. It never records or uses the microphone or meeting cable. **Save** remembers the voice ID separately for each language. The Apple list uses the target locale and excludes novelty voices. If a saved voice is unavailable, select a new one. If Phonon fails to load, reinstall the app or select Apple explicitly.
3. In **History & logs**, turn on **Save segment recordings** if desired, select a folder you control and save. Recording applies to meetings and main window tests. A red indicator appears when enabled. Both recording and text export start off after every launch. Use a folder outside cloud sync to keep the files on this Mac.
4. After stopping, open **Latest recording** to compare speech and text side by side, or use the folder button. Each run has its own dated folder. Reopen any session later via its `index.html`. Keep the WAV files next to it. **Clear** clears the window only. To remove a saved recording, delete its folder in Finder.

Each confirmed segment gets a sequence number, an input WAV, an output WAV if any audio played, and a UTF-8 JSON record. Input is the 16 kHz mono PCM fed to speech recognition, sliced by the recognizer's frame range. The most recent unconfirmed audio is buffered for up to two minutes. An unfinished draft or audible tail at stop is marked unconfirmed and is never synthesized.

Output is the original mono Float32 signal for buffers acknowledged by the player as played back. It excludes warm-up sound, discarded buffers and anything sent to the device by other apps. A stop can omit part of the last in-flight buffer. Device volume, hardware conversion, meeting processing and the remote listener's audio are outside this measurement. JSON includes the language pair, voice ID, sample rates, input frame bounds, transcript, translation, confirmation-to-queue milliseconds and completion status.

**Save transcript and translation** independently writes two UTF-8 files, `transcript.txt` and `translation.txt`, at the end of the session. Confirmed lines share a number and a start time relative to the session. An interrupted translation is marked **[번역 미완료] (translation incomplete)**. Text alone creates no WAV, JSON or HTML review files. Open **Latest transcript** or the folder button. With both options enabled the review page remains the main link and JSON records also identify the selected models.

**Save log...** exports a separate diagnostic JSON file. The last 200 events in memory include the language pair, model IDs, route, timing and error codes. Audio, transcripts, translations, keywords, device names and paths are excluded. **Clear** in this tab clears the in-memory log. Files already exported remain in the chosen directory.

## Connect to Zoom or Google Meet

Speech Relay automatically uses the installed **Speech Relay Mic** driver when available. Without it, the app publishes an input-only aggregate using a [Core Audio process tap](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps). Neither route needs BlackHole. More than one app can read the microphone. Close unwanted listeners before you transmit.

| Route | When to use it | What the receiving app opens |
| --- | --- | --- |
| Temporary aggregate | Try this first if your Mac has a working default input | A muted tap of the app output. The browser may also need macOS system audio permission. |
| Optional [SpeechRelay-Mic installer](https://github.com/9bow/speech-relay/releases/download/v0.5.2/SpeechRelay-Mic-0.5.2-macos-arm64.pkg) | A Mac with no eligible default input, or a browser that cannot read the tap | A 48 kHz mono virtual microphone. The app writes to a separate hidden output that cannot become a system speaker. |

The main app includes the [HAL plug-in](https://developer.apple.com/documentation/coreaudio/creating-an-audio-server-driver-plug-in) installer. Open **Meeting setup > Open mic installer** to review it in Installer. If downloading the standalone package, verify the [checksum](https://github.com/9bow/speech-relay/releases/download/v0.5.2/SpeechRelay-Mic-0.5.2-macos-arm64.pkg.sha256) before opening it. The installer is unsigned and the plug-in uses an ad hoc signature. Stop if macOS blocks installation. Installation requires administrator approval and a restart. No driver installs automatically. See [installation, verification and removal](docs/BrowserCheck.md).

Keep an existing physical default input. If **System Settings > Sound > Input** has no selection after installation, select **Speech Relay Mic** there and reopen the browser. The app never sets system defaults. Expect **Meeting mic (driver)** when the plug-in is present. Re-select the named microphone in Meet after changing routes because the devices have different IDs.

| Setting | Device |
| --- | --- |
| Speech Relay microphone input | Physical microphone or headset |
| Speech Relay meeting microphone | Speech Relay Mic |
| Zoom or Meet microphone | Speech Relay Mic, possibly followed by (Virtual) or (Aggregate) |
| Zoom or Meet speakers | Headphones |
| Mac sound output and sound effects | Physical output |

1. Before joining a call, choose a voice in **Settings**. Click **Turn on** beside **Speech Relay Mic**. This publishes a silent input even without a physical microphone. Local previews are disabled while this input is public.
2. Keep the Mac unlocked. Select the named device in the meeting app and review microphone access requests for the app and website. The aggregate also uses system audio permission. Leave normal browser processing enabled.
3. Close any other listeners, including the optional receiver. **Waiting for connection** means no reader was detected. **In use by another app** means at least one client opened the device. It cannot identify the client or prove delivery. **Send sample** becomes available when a reader connects. Losing the reader cancels the example, even during model preparation. Reconnecting requires a new click.
4. Click **Start interpreting**, give Speech Relay microphone access and speak a sentence. Confirm the other participant hears only the translation. If speech is cut off, check the meeting app's noise suppression settings.
5. Press **Stop** or Escape to stop sending speech. **Mute in the meeting app before clicking Turn off or closing Speech Relay.** Removing a temporary aggregate can cause meeting software to switch to a physical microphone. The app also cleans up its own abandoned aggregate and tap after an unexpected exit. An installed driver stays listed and returns silence without a feed.

### Check the audio before joining

- **Zoom Workplace for Mac**. Open **Settings > Audio**. Select **Speech Relay Mic** under Microphone. Wait for the reader, click **Send sample** and start **Test microphone** when the app displays **Sending sample.**. If Zoom only opens the stream when the test starts, start it first. The first model load can take longer than Zoom's recording window. Repeat after preparation and listen for the complete sentence in Zoom's own playback.
- **Google Meet**. Use the [microphone dropdown](https://support.google.com/meet/answer/10409699?hl=en) on the preview screen or the arrow beside the microphone in a call. Select the named device, unmute for a test and check the input meter when the translation plays. A speaker test only checks playback. For English output, select English for transcription. Verify with a recording or a second listener. An empty transcript alone cannot distinguish silence from a recognition error.
- **Live translation**. Speech Relay only sends synthesized audio after a phrase is confirmed. Silence during the original speech is expected. The displayed milliseconds measure confirmation to the first queued audio block. Network and meeting playback time are excluded.
- **Permission delay**. If the input was opened while the screen was locked, unlock the Mac and review the receiving app's audio requests. Then reselect the microphone, reopen the Audio panel or reload the meeting preview. Speech Relay cannot grant these permissions for other apps.
- **No system default input**. Chromium can open a synthetic source even when the right name is selected. See [the diagnosis and reproduction](docs/BrowserAudio.md). Use an eligible input or the optional driver and relaunch the browser. The temporary aggregate still requests 44.1 kHz when no system input exists for clients that open unprocessed audio.
- **Bluetooth headset**. Opening a [headset microphone](https://support.apple.com/en-us/102217) can change the hardware format and [stop the audio engine](https://developer.apple.com/documentation/avfaudio/avaudioengineconfigurationchangenotification). Speech Relay opens capture first and recovers playback on the same output. It discards interrupted buffers to avoid replaying partial speech. If the device is replaced, check the route and restart. Using the Mac's built-in microphone and headphones for output also avoids a headset microphone switch.

In aggregate mode, the app keeps its player bound to the physical output for clocking. The tap selects this process only and uses the [muted behavior](https://developer.apple.com/documentation/coreaudio/catapmutebehavior) to route audio away from the speaker. The microphone is never played into the tap directly. If you already have a duplex virtual cable such as BlackHole, you can select it manually instead. Keep other apps and system sounds off that cable.

On a Mac mini with no physical input, Zoom Workplace 7.3.0 previously recorded and replayed the full aggregate example. See [browser verification](docs/BrowserAudio.md) for the Chrome and Dia checks and limits.

### Compare browser input without joining a call

Use the browser check included in the app. Developers can build the [extended test kit](docs/BrowserCheck.md) with `./scripts/package-release.sh`. The kit and receiver are local diagnostics and are excluded from new release assets.

1. Close meeting tabs and the receiver, stop interpreting and leave **Speech Relay Mic** on. In **Meeting setup > Check browser audio**, choose the browser used for the meeting. This opens a local file. If device labels are hidden, **장치 이름 확인** (show device names) briefly opens the default input for permission and stops it before any recording.
2. Click **기본 설정으로 시험** (test default settings). When the app indicates an active reader, click **Send sample**. The page records up to 15 seconds from the explicitly selected Speech Relay input. It rejects a missing, ambiguous or mismatched device. Stop early if the app still shows **Waiting for connection**.
3. Replay the clip quietly. Follow the **WebRTC** link to repeat the test across two local peers. Switching modes clears the recordings. If needed, compare **음성 처리 끄고 시험** (test without audio processing), which requests no echo cancellation, noise suppression or automatic gain control only for the diagnostic stream. It cannot change Meet settings.

The checker displays the actual input track rate when available and scans the entire decoded recording after capture. A clip at or below -72 dBFS may still have opened the correct device. If you sent the example and both clips are silent, close the test tab and try the same device in Chrome before changing audio hardware. A peak above the threshold still requires a listening check.

| Playback | Next check |
| --- | --- |
| Both contain the translated sentence | Check the Meet site's microphone permission and the exact device on the pre-join screen. A local clip only verifies the browser input path. |
| Only the second contains speech | Check the system default input, especially if the first contains a periodic tone. Try the optional driver and repeat the first test. |
| Both are silent, beep or fail to open | Recheck device identity, site and browser microphone permissions, and system audio access for the aggregate. Compare with the native receiver. |

macOS handles system audio access separately for each receiving app. [Apple documents the usage description required for tap capture](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps). [Chromium's Mac build](https://github.com/chromium/chromium/blob/main/chrome/tools/build/mac/infoplist_strings_util.cc#L188) includes it. The [Dia 1.63.0 build 94068 archive](https://releases.diabrowser.com/release/Dia-1.63.0-94068.zip) had a microphone description but no `NSAudioCaptureUsageDescription` in its app or helper property lists or localized InfoPlist strings. This is a compatibility clue. It does not establish the cause of silence on a specific Mac.

### Optional independent input meter

**Speech Relay Receiver** is a separate diagnostic app. It is not needed for meetings. To build it locally, run `./scripts/build-receiver.sh` and open `dist/Speech Relay Receiver.app`. It checks the device identity and composition before opening it and never saves or plays the samples.

1. Turn on Speech Relay Mic in the main app. Click **수신 시작** (start receiving) in the receiver.
2. Wait for **연결됐습니다** (connected) and the 20-second countdown. Only incoming audio buffers start the countdown. Then click **Send sample** in the main app. **신호를 수신했습니다** (signal received) means the receiver observed a signal. Close the receiver before checking whether Zoom or the browser is reading the device.
3. If the countdown never starts, check **System Settings > Privacy & Security > Screen & System Audio Recording > System Audio Recording Only** for the receiving app. [Reading a Core Audio tap can require system audio access](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps). The meter does not need screen video. The receiver retries a Core Audio IPC timeout once after releasing the old callback. Cancelling prevents a retry. Once the device starts, two seconds without callbacks produces a separate error from twenty seconds of silent audio.

## Runtime design

Speech Relay uses [9bow/OST 0.3.9](https://github.com/9bow/OST/tree/v0.3.9) for its model catalog, installer, vocabulary and MLX adapters. It captures only the selected microphone. Its virtual microphone tap is limited to this app's output. The default path is shown below.

```text
Microphone -> 16 kHz mono PCM -> Apple Speech -> final text -> Apple Translation
                                      |                             |
                               live transcript                translated text
                                                                    |
Meeting microphone <- Speech Relay Mic <- AVAudioEngine <- speech synthesis
```

- [SpeechAnalyzer](https://developer.apple.com/documentation/speech/speechanalyzer) and SpeechTranscriber stream live text. The app normally requests finalization after about 400 ms of quiet. Korean allows a one-second pause before the predicate unless a recent draft covers the end of speech and has a common ending or short reply. The model can also finalize independently. Only final text proceeds to translation and speech.
- During continuous Korean speech, a complete sentence or a substantial coordinated clause with context on both sides can be translated early. After three seconds of unconfirmed audio the app can also check for a complete predicate during a 320 ms pause. Elapsed time alone never splits a word. These rules are conservative. A condition, quotation or late predicate may need the rest of the sentence.
- The app checks the boundary against the final text and uses [word timestamps](https://developer.apple.com/documentation/speech/speechtranscriber/resultattributeoption/audiotimerange) to pass remaining audio to a fresh recognizer. If the boundary cannot be verified, the whole unconfirmed phrase is reconsidered with more context. The microphone stays open. The in-memory buffer holds up to 16 seconds of recent input, and replayed samples are recorded only once. If the phrase extends beyond the buffer, recognition continues until a pause or a natural final.
- Nearby Korean final fragments stay together until a sentence or verified clause ends, the input has a gap of at least a second, or recognition updates stop for 1.2 seconds. Drafts remain in the preview. Normal end of input flushes final text and stopping cancels pending speech.
- [TranslationSession](https://developer.apple.com/documentation/translation/translationsession) uses installed models and requests the selected strategy on macOS 26.4 and later. Earlier macOS 26 releases use the available on-device strategy.
- [Phonon](Sources/SpeechRelay/PhononVoice.swift) streams 24 kHz audio through Core ML on the CPU. Its model and preset load before capture. The Apple engine uses [AVSpeechSynthesizer.write](https://developer.apple.com/documentation/avfaudio/avspeechsynthesizer/write(_:tobuffercallback:)). All engines feed a player bound to the selected output. Capture continues during playback. The pipeline limits queued work and reports overload if it cannot keep up.
- **Final to first audio** measures time from transcript confirmation to queuing the first audio buffer, including any wait behind earlier speech. It excludes endpoint detection, the remaining playback delay and meeting network latency.
- The window shows up to 50 confirmed lines. Recording is opt-in and independent of this limit. Speech Relay does not send speech or text to a model service. The meeting app transmits the translated audio according to its own settings.

## Verification

```sh
swift test
RELAY_INTEGRATION=1 swift test
RELAY_PUBLIC_MIC_TEST=1 swift test --filter VirtualMicrophoneTests
# After ./scripts/build.sh
RELAY_PHONON_PACK="dist/Speech Relay.app/Contents/Resources/Phonon" swift test -c release --filter PhononPackTests
RELAY_PHONON_PACK="dist/Speech Relay.app/Contents/Resources/Phonon" \
  RELAY_INTEGRATION=1 RELAY_PUBLIC_MIC_TEST=1 swift test -c release --no-parallel
```

To test the optional CosyVoice installation, set `RELAY_PHONON_PACK` as above and `RELAY_COSY_ROOT` to a private test directory, then run `swift test --filter CosyVoiceTests`. This downloads the models on first use. It synthesizes an English preset twice and uses a synthetic WAV as a personal reference for Korean. It does not use the microphone or speakers.

The default suite checks simulated providers, Korean clause boundaries, routes, settings and recorded files. The pack tests synthesize all three voices and check cancellation and restart. The optional integration suite needs Korean and English speech assets, the Korean-English translation pack, at least two US English voices and a physical default output. It translates synthesized speech in both directions, compares saved WAV samples with the input and output, recognizes the saved speech in the target language, repeats speech over steady noise and sends silence through the physical output. The continuous Korean test also checks that English audio starts before the source finishes, the final predicate is preserved and the recorded segments meet at the same sample. It does not use the microphone.

The public microphone tests verify stable identity, reconnection, reader loss and unchanged default devices. They destroy only temporary aggregates. With the driver installed they check hidden playback and persistence after shutdown. Run away from calls with recording apps closed. The [browser checklist](docs/BrowserCheck.md) tests a receiving client separately.

To exercise the optional models, install all four Qwen models from **Settings > Models**, prepare English Apple Dictation and build the app. This adds an offscreen settings test, a corruption check on a temporary copy and mixed Apple/MLX example sessions. The test runner needs the same Metal library as the app.

```sh
swift test -c release --no-parallel
bin="$(swift build -c release --show-bin-path)"
cp "dist/Speech Relay.app/Contents/Resources/mlx-swift_Cmlx.bundle/default.metallib" \
  "$bin/SpeechRelayPackageTests.xctest/Contents/MacOS/mlx.metallib"
RELAY_MLX_MODELS="$HOME/Library/Application Support/Speech Relay" \
  RELAY_PHONON_PACK="dist/Speech Relay.app/Contents/Resources/Phonon" \
  RELAY_DICTATION_TEST=1 RELAY_INTEGRATION=1 RELAY_PUBLIC_MIC_TEST=1 \
  swift test -c release --skip-build --no-parallel
```

## Releases

The [Build Release workflow](.github/workflows/release.yml) follows the manual build and tag publication model used by [9bow/OST](https://github.com/9bow/OST/blob/main/.github/workflows/release.yml). Run it on a branch with publishing off to test and store a workflow artifact. To publish, update the bundle version in `Resources/Info.plist`, add `docs/releases/v<VERSION>.md`, push a matching version tag, and dispatch **Build Release** on that tag with **publish** enabled. The macOS job runs the default tests, builds both apps and the driver, runs the plug-in in a test host, checks signatures after extraction, synthesizes speech with the packaged model and generates the browser kit and checksums. Only the main app ZIP, optional microphone PKG and their two SHA-256 files are uploaded. Keep the receiver and browser kit out of the release notes and downloads. Only the release job can write repository contents.

To reproduce the package checks locally, run `RELEASE_TAG=v0.5.2 ./scripts/package-release.sh`. The two app archives contain only the app bundles. Session data, generated examples and local preferences stay outside the archives.

## Adding models

[Interpreter.swift](Sources/SpeechRelay/Interpreter.swift) defines the provider contracts. [ModelSettings.swift](Sources/SpeechRelay/ModelSettings.swift) stores the choices. [MLXModels.swift](Sources/SpeechRelay/MLXModels.swift) selects the Apple or MLX providers for each run.

- A `Recognizing` adapter exposes the source language, consumes 16 kHz mono Int16 blocks and reports provisional or final text with start and end frames on the input sample clock. When recording is enabled, forward the same blocks to the recorder before reporting the corresponding results.
- A `Translating` adapter receives one confirmed utterance at a time and returns target text in order.
- A `Synthesizing` adapter streams mono Float32 blocks at a stable sample rate and must honor stop. Implement `OutputVoice` for a selectable engine to provide its name and stable ID for recordings and warm it up before capture.

No MLX weights or external inference clients are bundled. Keep expensive inference off the main actor. For a network provider, add explicit user opt-in, describe what leaves the Mac and update the local-only indicator before enabling it.
