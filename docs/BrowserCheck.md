# Speech Relay browser check

Use this kit on an Apple Silicon Mac with macOS 26 or later. Quit old copies of Speech Relay, close other microphone readers and work off a call. The two apps and the optional microphone plug-in are signed ad hoc. The installer is unsigned and these builds are not notarized. Stop if verification fails or your Mac blocks installation.

## Set up

Open `Guide/index.html` in the extracted kit for illustrated steps in Korean. The same guide is in **설정 > 사용 방법**. Keep the guide images next to the HTML file. You can test with the default Apple models without downloading any MLX weights.

1. In the extracted kit folder, run `shasum -a 256 -c ./*.sha256`. Extract the main app ZIP into a fresh folder. The Receiver ZIP is for a separate native level check.
2. Check **System Settings > Sound > Input**. Keep a working physical input selected when one exists. Keep system output, alerts and meeting speakers on physical devices.
3. For a Mac with no eligible default input, or to avoid the process tap for a browser, open **회의 연결 방법 > 전용 마이크 설치 파일 열기** in the app or use the identical **SpeechRelay-Mic** package in this kit. Finish installation once and restart macOS. This is a system-wide change requiring administrator approval. No BlackHole installation is required. The package contains only `/Library/Audio/Plug-Ins/HAL/SpeechRelay.driver`. It has no install scripts. When no other default input exists, select **Speech Relay Mic** in Sound if needed. Reopen the browser after the device change.
4. Open **Speech Relay.app**, select Korean to English and click **켜기**. With the plug-in installed the app shows **회의용 마이크 (드라이버)**. The named device may have a **(Virtual)** suffix. Without the plug-in it uses a temporary **(Aggregate)** input. An actual microphone is only needed to interpret live speech.

## Test Chrome and Dia separately

1. Open [the test page](web/BrowserCheck.html) in the target browser. If local files are unavailable, run `python3 -m http.server 8765 --bind 127.0.0.1 --directory web` from the kit folder and visit [the local page](http://127.0.0.1:8765/BrowserCheck.html). Stop the server with Control-C afterwards.
2. **장치 이름 확인** requests browser microphone access if labels are hidden. It may briefly open the default input to reveal labels without recording. The check records only a unique, explicitly selected Speech Relay input. Aggregate capture can also require system audio access for the receiving browser.
3. Click **1. 기본 설정으로 시험**. After the app shows **다른 앱에서 사용 중**, click **예문 송출** once. Wait for playback to finish and replay the recorded clip quietly. The English sentence should be about starting today's meeting. The clip stays in the tab. If supported, this kit can transcribe replay locally using the browser's English pack. The download button is optional.
4. Follow the **WebRTC** link and repeat. This records the far end of a connection inside the browser, with no external signaling or ICE servers. Check for the same words and note the reported processing flags, device, rate and packet loss. Changing modes clears the previous recordings. A moving meter, a packet count or a beep is insufficient.
5. If speech is missing, use **2. 음성 처리 끄고 시험** only as a comparison. It has no effect on Meet. A periodic tone warrants checking the default input and restarting the browser. If you still see **(Aggregate)** after installation, check that the Mac restarted and the app shows the driver label.
6. Close the test page and Receiver. In Google Meet's pre-join screen, choose the named **Speech Relay Mic** again. Allow microphone access for the site. Leave normal processing enabled. Send the example and check the meter while the translated sentence plays. A remote listener or an authorized recording is needed to verify end-to-end delivery in a call.

## Troubleshooting silent Aggregate input in Dia

If Chrome receives speech but Dia records silence, check the receiving browser's system audio permission. The temporary Aggregate uses a process tap. Microphone access and the app's **다른 앱에서 사용 중** indicator alone do not establish that Dia receives audio.

1. Leave the call and save your work. Open **System Settings > Privacy & Security > Screen & System Audio Recording**.
2. Check **System Audio Recording Only** even if Dia is enabled in the upper list. This grants access to other apps' audio. If you approve that access, use the lower list's add button to add Dia and enable it.
3. Quit and reopen Dia, reselect **Speech Relay Mic (Aggregate)** and repeat the default browser check. Listen for the English sentence, then verify it from a second device in a test call.

On macOS 26.5.1 with Dia 1.63.0, simultaneous recordings contained English in Chrome and only zeros in Dia, even with Dia's processing disabled. After adding Dia to the audio-only list and restarting it, both browsers captured the sentence with default processing. A listener on a phone also confirmed the Meet audio. The test did not isolate the permission change from the restart.

## Remove the optional driver

Quit audio apps and close meetings first. In Finder use **Go > Go to Folder** and open `/Library/Audio/Plug-Ins/HAL`. Move only **SpeechRelay.driver** to the Trash with administrator approval. Restart the Mac and check your default input. Without the driver the app uses the temporary aggregate again.
