# Speech Relay

A one-way, on-device interpreter for meetings on Apple Silicon Macs running macOS 26 or later. The default pair is Korean to US English. The app also offers Japanese, Mandarin (China), Spanish, French and German, subject to the speech, translation and voice assets on the Mac.

## Try it

Download the main ZIP and matching SHA-256 file from [Releases](https://github.com/9bow/realtime-speech-translator/releases). Check the archive in its download directory with `shasum -a 256 -c SpeechRelay-0.1.2-macos-arm64.zip.sha256`. Unzip it and open **Speech Relay.app**. The separate receiver is optional.

Build from source with Xcode 26.4 or newer and the macOS SDK. No package dependencies, API keys or model accounts are required.

```sh
./scripts/build.sh
open "dist/Speech Relay.app"
```

The script builds a locally signed app with a microphone usage description. Use the app bundle for microphone access. The local signature is ad hoc and the app is not notarized.

Click **예문 미리 듣기** to try the selected language pair without microphone access. Speech Relay synthesizes a source sentence, feeds that audio into the live recognizer at microphone speed and plays the translated result through the Mac's default physical output. This preview does not test the meeting connection. Select physical headphones or speakers as the Mac's output if preview is unavailable.

To evaluate your own voice without a virtual audio device, select a microphone and click **내 목소리 테스트**. Speak one sentence and pause, or click **말하기 완료**. The app closes the microphone on the first confirmed sentence or when you finish manually, then plays the translation locally. **중지** cancels playback and saves any partial recording if enabled. Use **통역 시작** for continuous meeting translation.

If the app is waiting for microphone access and there is no prompt, press **중지** and check **System Settings > Privacy & Security > Microphone** for Speech Relay. A late response cannot start a stopped session. [macOS remembers the microphone decision](https://developer.apple.com/documentation/avfoundation/avcapturedevice/requestaccess(for:completionhandler:)). Neither example button requests access to the physical microphone.

macOS may need to download language assets on first use. Use **번역 팩 설치** if prompted, then start again. Voice availability depends on the voices installed in System Settings. Prepare the pair before joining a call.

## Choose a voice and review recordings

1. Set the output language. Open **설정** with the gear button or Command+, while idle.
2. Choose an installed voice and press **미리 듣기**. The preview speaks a fixed sentence directly through the Mac's physical output. It never records or uses the microphone or meeting cable. **저장** remembers the voice ID separately for each language. The list uses the target locale and excludes voices marked as novelty voices by macOS. Switch back to **시스템 기본 음성** if a saved voice has been removed.
3. Optionally turn on **구간별 녹음 저장**, select a folder you control and save. Recording applies to meetings and both main window tests. A red indicator appears when enabled. Recording starts off after every launch. Choose a local folder outside cloud sync if the audio must stay on the Mac.
4. After stopping, open **최근 녹음** to compare speech and text side by side, or use the folder button. Each run has its own dated folder. Reopen any session later via its `index.html`. Keep the WAV files next to it. **지우기** clears the window only. To remove a saved recording, delete its folder in Finder.

Each confirmed segment gets a sequence number, an input WAV, an output WAV if any audio played, and a UTF-8 JSON record. Input is the 16 kHz mono PCM fed to speech recognition, sliced by the recognizer's frame range. The most recent unconfirmed audio is buffered for up to two minutes. An unfinished draft or audible tail at stop is marked unconfirmed and is never synthesized.

Output is the original mono Float32 signal for buffers acknowledged by the player as played back. It excludes warm-up sound, discarded buffers and anything sent to the device by other apps. A stop can omit part of the last in-flight buffer. Device volume, hardware conversion, meeting processing and the remote listener's audio are outside this measurement. JSON includes the language pair, voice ID, sample rates, input frame bounds, transcript, translation, confirmation-to-queue milliseconds and completion status.

## Connect to Zoom or Google Meet

The default **Speech Relay Mic** uses a public [Core Audio process tap](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps) and an input-only aggregate device. It needs no driver installation, administrator password or change to the system audio defaults. Like other input devices it can be opened by multiple apps. Close any unwanted listeners before you transmit.

| Setting | Device |
| --- | --- |
| Speech Relay microphone input | Physical microphone or headset |
| Speech Relay meeting microphone | Speech Relay Mic |
| Zoom or Meet microphone | Speech Relay Mic, possibly followed by (Aggregate) |
| Zoom or Meet speakers | Headphones |
| Mac sound output and sound effects | Physical output |

1. Before joining a call, choose a voice in **설정**. Click **켜기** beside **Speech Relay Mic**. This publishes a silent input even without a physical microphone. Local previews are disabled while this input is public.
2. Keep the Mac unlocked. In the receiving app, choose **Speech Relay Mic** explicitly. Check macOS microphone and system audio access requests for that app. Browsers also need microphone access for the meeting site. Review each request before granting access.
3. Close any other listeners, including the optional receiver. **연결 대기** means no reader was detected. **다른 앱에서 사용 중** means at least one client opened the device. It cannot identify the client or prove delivery. **예문 송출** becomes available when a reader connects. Losing the reader cancels the example, even during model preparation. Reconnecting requires a new click.
4. Click **통역 시작**, give Speech Relay microphone access and speak a sentence. Confirm the other participant hears only the translation. If speech is cut off, check the meeting app's noise suppression settings.
5. Press **중지** or Escape to end interpretation. The virtual input stays available and silent. **Mute in the meeting app before clicking 끄기 or closing Speech Relay.** Removing a device can cause meeting software to switch to the physical microphone. On normal shutdown the app removes the virtual input and tap. On the next launch it also checks for its own abandoned pair after an unexpected exit.

### Check the audio before joining

- **Zoom Workplace for Mac**. Open **Settings > Audio**. Select **Speech Relay Mic** under Microphone. Wait for the reader, click **예문 송출** and immediately start **Test microphone**. If Zoom only opens the stream when the test starts, start it first. On the first run, models may take longer than Zoom's recording window. Let them load and repeat. Listen for the complete translated sentence in Zoom's own playback.
- **Google Meet**. Use the [microphone dropdown](https://support.google.com/meet/answer/10409699?hl=en) on the preview screen or the arrow beside the microphone in a call. Select the named device, unmute for a test and check the input meter when the translation plays. A speaker test only checks playback. For English output, select English for transcription. Verify with a recording or a second listener. An empty transcript alone cannot distinguish silence from a recognition error.
- **Live translation**. Speech Relay only sends synthesized audio after a phrase is confirmed. Silence during the original speech is expected. The displayed milliseconds measure confirmation to the first queued audio block. Network and meeting playback time are excluded.
- **Permission delay**. If the input was opened while the screen was locked, unlock the Mac and review the receiving app's audio requests. Then reselect the microphone, reopen the Audio panel or reload the meeting preview. Speech Relay cannot grant these permissions for other apps.
- **No system default input**. On a Mac mini with no physical microphone, Chrome listed the aggregate but produced a synthetic test signal in Zoom Web. Chromium [checks the default input](https://github.com/chromium/chromium/blob/main/media/audio/mac/audio_manager_mac.cc#L639-L641) [before querying the requested device](https://github.com/chromium/chromium/blob/main/media/audio/audio_system_helper.cc#L101-L120). The aggregate could not be the system default on that Mac. Use Zoom desktop for a microphone-free test. Speech Relay never changes the system defaults.
- **Bluetooth headset**. Opening a [headset microphone](https://support.apple.com/en-us/102217) can change the hardware format and [stop the audio engine](https://developer.apple.com/documentation/avfaudio/avaudioengineconfigurationchangenotification). Speech Relay opens capture first and recovers playback on the same output. It discards interrupted buffers to avoid replaying partial speech. If the device is replaced, check the route and restart. Using the Mac's built-in microphone and headphones for output also avoids a headset microphone switch.

The app keeps its player bound to the physical output for clocking. The tap selects this process only and uses the [muted behavior](https://developer.apple.com/documentation/coreaudio/catapmutebehavior) to route audio away from the speaker. The microphone is never played into the tap directly. If you already have a duplex virtual cable such as BlackHole, you can select it manually instead. Keep other apps and system sounds off that cable.

**Verified locally** on an Apple Silicon Mac mini running macOS 26.6.2 with no physical input or external audio driver. Zoom Workplace 7.3.0 recorded and replayed the full English translation of the Korean example in its microphone test. The silent control stayed silent. A forced engine stop before the first translated buffer also recovered in Zoom. Google Meet, a remote participant and a physical Bluetooth headset require separate verification.

### Optional independent input meter

The **Speech Relay Receiver** download is a separate diagnostic app. It is not needed for meetings. To build it locally, run `./scripts/build-receiver.sh` and open `dist/Speech Relay Receiver.app`. It checks the device identity and composition before opening it and never saves or plays the samples.

1. Turn on Speech Relay Mic in the main app. Click **수신 시작** in the receiver.
2. Wait for **연결됐습니다** and the 20-second countdown. Only incoming audio buffers start the countdown. Then click **예문 송출** in the main app. **신호를 수신했습니다** means the receiver observed a signal. Close the receiver before checking whether Zoom or the browser is reading the device.
3. If the countdown never starts, check **System Settings > Privacy & Security > Screen & System Audio Recording > System Audio Recording Only** for the receiving app. [Reading a Core Audio tap can require system audio access](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps). The meter does not need screen video. The receiver retries a Core Audio IPC timeout once after releasing the old callback. Cancelling prevents a retry. Once the device starts, two seconds without callbacks produces a separate error from twenty seconds of silent audio.

## Runtime design

The design draws on [9bow/OST](https://github.com/9bow/OST), especially its separation of Apple speech and translation providers and its handling of provisional results. Speech Relay transcribes only the selected microphone. Its virtual microphone tap is limited to this app's output.

```text
Microphone -> 16 kHz mono PCM -> Apple Speech -> final text -> Apple Translation
                                      |                             |
                               live transcript                translated text
                                                                    |
Meeting microphone <- Speech Relay Mic <- AVAudioEngine <- speech synthesis
```

- [SpeechAnalyzer](https://developer.apple.com/documentation/speech/speechanalyzer) and SpeechTranscriber stream live text. The app asks for early finalization after about 400 ms of quiet relative to recent background levels. The model can finalize independently. A long or noisy utterance may take longer. Only final text proceeds to speech, since spoken corrections cannot be taken back.
- [TranslationSession](https://developer.apple.com/documentation/translation/translationsession) uses installed models and requests the low-latency strategy on macOS 26.4 and later. On earlier macOS 26 releases it uses the available on-device strategy.
- [AVSpeechSynthesizer.write](https://developer.apple.com/documentation/avfaudio/avspeechsynthesizer/write(_:tobuffercallback:)) streams audio into a player bound to the selected output. Capture continues during playback. The pipeline limits queued work and reports overload if it cannot keep up.
- **확정 후 합성** measures time from transcript confirmation to queuing the first audio buffer, including any wait behind earlier speech. It excludes endpoint detection, the remaining playback delay and meeting network latency.
- The window shows up to 50 confirmed lines. Recording is opt-in and independent of this limit. Speech Relay does not send speech or text to a model service. The meeting app transmits the translated audio according to its own settings.

## Verification

```sh
swift test
RELAY_INTEGRATION=1 swift test
RELAY_PUBLIC_MIC_TEST=1 swift test --filter VirtualMicrophoneTests
RELAY_INTEGRATION=1 RELAY_PUBLIC_MIC_TEST=1 swift test -c release --no-parallel
```

The default suite checks simulated providers, routes, settings and recorded files. The optional suite needs Korean and English speech assets, the Korean-English translation pack, at least two US English voices and a physical default output. It translates synthesized speech in both directions, compares saved WAV samples with the input and output, recognizes the saved speech in the target language, repeats speech over steady noise and sends silence through the physical output. It does not use the microphone.

The public microphone tests create and remove a real temporary device, verify its stable ID across reconnection and check that the default devices are unchanged. Enabling both flags also simulates a connected reader, reader loss and unexpected device removal. The integration tests stop a real playback engine and check recovery and playback receipts. Run these tests away from calls with recording apps closed. The meeting checklist above exercises the actual microphone and client separately.

## Releases

The [Build Release workflow](.github/workflows/release.yml) follows the manual build and tag publication model used by [9bow/OST](https://github.com/9bow/OST/blob/main/.github/workflows/release.yml). Run it on a branch with publishing off to test and store a workflow artifact. To publish, update the bundle version in `Resources/Info.plist`, add `docs/releases/v<VERSION>.md`, push a matching version tag, and dispatch **Build Release** on that tag with **publish** enabled. The macOS job runs the default tests, builds both apps, checks signatures after extraction and generates checksums. Only the release job can write repository contents.

To reproduce the package checks locally, run `RELEASE_TAG=v0.1.2 ./scripts/package-release.sh`. The archives contain only the app bundles. Session data, generated examples and local preferences stay outside the archives.

## Adding models

[Interpreter.swift](Sources/SpeechRelay/Interpreter.swift) defines the provider contracts. [SessionModel.swift](Sources/SpeechRelay/SessionModel.swift) creates the providers for each run. Replace individual providers there and keep the capture and playback routing unchanged.

- A `Recognizing` adapter consumes 16 kHz mono Int16 blocks and reports provisional or final text with start and end frames on the input sample clock. When recording is enabled, forward the same blocks to the recorder before reporting the corresponding results.
- A `Translating` adapter receives one confirmed utterance at a time and returns target text in order.
- A `Synthesizing` adapter streams mono Float32 blocks at a stable sample rate and must honor stop. Prepare the corresponding output format before capture.

MLX and remote services are extension points. No MLX weights or external inference clients are bundled. Keep expensive inference off the main actor. For a network provider, add explicit user opt-in, describe what leaves the Mac and update the local-only indicator before enabling it.
