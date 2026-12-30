# Browser microphone diagnosis

## The failure on a Mac with no default input

The affected Mac mini had a built-in output, no physical input and no system default input. The temporary tap was listed as **Speech Relay Mic (Aggregate)** but Core Audio reported that it could not be a default input. Changing its nominal rate did not change that capability.

1. Chromium's [Mac audio manager](https://github.com/chromium/chromium/blob/main/media/audio/mac/audio_manager_mac.cc#L639-L641) uses the default input to establish whether inputs exist. [Input parameter discovery](https://github.com/chromium/chromium/blob/main/media/audio/audio_system_helper.cc#L101-L120) can return early even for an exact device ID.
2. The [input manager](https://github.com/chromium/chromium/blob/main/content/browser/renderer_host/media/audio_input_device_manager.cc#L204) substitutes [unavailable-device parameters](https://github.com/chromium/chromium/blob/main/media/base/audio_parameters.cc#L369-L377), including `AUDIO_FAKE`. The [processing path](https://github.com/chromium/chromium/blob/main/media/webrtc/audio_processor.cc#L599-L614) carries the format forward. Chrome's stream log on this Mac showed the requested Speech Relay ID with `FAKE` at 48 kHz. The app observed no reader.
3. The [unprocessed path](https://github.com/chromium/chromium/blob/main/third_party/blink/renderer/modules/mediastream/local_media_stream_audio_source.cc#L68) requests low-latency PCM. At 44.1 kHz it opened the aggregate and the example was intelligible. Disabling just gain control or just noise suppression still produced the synthetic signal. Disabling echo cancellation in isolation also disabled the other processing on the tested track.

This explains a periodic signal on this Mac. It does not establish why a particular recording made on a MacBook with a real default input was silent. A successful AirPods call establishes that the browser can open the physical microphone. Process-tap access also depends on the receiving app's macOS system audio permission.

## Driver route

[SpeechRelay.driver](../Driver/SpeechRelay.c) exposes a default-capable microphone to Core Audio. A hidden, non-defaultable output feeds it from the app. Both endpoints are mono Float32 at 48 kHz with a shared hardware timebase. A timestamped ring adds one 512-frame period (10.7 ms) of buffering. Missing samples yield zero. The driver resets the ring on reconnection. The driver does not open a physical device, create a process tap, or change browser constraints.

The output is hidden from the device picker. Its UID is discoverable in the source and hiding is not an access control boundary. As with any virtual cable, use only trusted local audio software. The app verifies endpoint identity, direction and format before transmission and disallows fallback to the speaker if the route breaks. The installed device remains visible after the app exits.

## Reproduction and test scope

Use [the browser checklist](BrowserCheck.md). Record the input identity, macOS default, actual processing flags, reader status and spoken words. Check both the direct recording and the receiving end of a local WebRTC pair. Absence of packet loss or a moving meter alone cannot establish intelligibility.

Testing used an M1 Mac mini running macOS 26.6.2, Chrome 159.0.8154.113 and the signed Dia 1.63.0 build 94068 in isolated, headless sessions. No meeting audio was used.

| Test | Observed result |
| --- | --- |
| Temporary aggregate, no default input, browser defaults | Both browsers returned a 400 Hz burst about every 500 ms. The receiving clips contained no recognized words and packet loss was zero. |
| Temporary aggregate, processing off for comparison | Both browsers opened the named device at 44.1 kHz. Both received 630 packets with zero lost during the live application example. On-device transcription recovered "Hello, let's start the meeting today." in both recordings. |
| Signed plug-in in a local test host | Loaded through its bundle factory. Checked device directions, default eligibility, 256/480-frame blocks, multiple readers, timestamp wrap and silence after disconnect. All 150,330 samples of a Phonon sentence and 83,710 samples of the app example matched at 48 kHz. |
| Separate browser processing control | Replayed that output through Chromium's test WAV input with the audio service in process. Both browsers retained echo cancellation, noise suppression and automatic gain control at 48 kHz. Both sentences were recovered in each browser with default and explicitly enabled processing, eight complete local WebRTC transcriptions. |
| Installed driver to browser | Pending a system installation test. The file-input control bypassed device selection. It cannot certify the installed route. |
| Google Meet | The unauthenticated pre-join screen denied access in both browsers before audio setup. No call was joined. Remote delivery remains unverified. |

The file-input control and the native plug-in host are independent checks. Neither test flag is part of Speech Relay or required for regular browser use. Run `./scripts/build-driver.sh` to repeat the bundle and package tests without installation. On a Mac with the driver installed, run `RELAY_PUBLIC_MIC_TEST=1 swift test -c release --no-parallel --filter VirtualMicrophoneTests` off a call, then check the actual browser without overriding any flags.
