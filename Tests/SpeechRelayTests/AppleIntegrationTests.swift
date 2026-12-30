import AVFoundation
import Testing
@testable import SpeechRelay

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["RELAY_INTEGRATION"] == "1"))
@MainActor
struct AppleIntegrationTests {
    @Test(.timeLimit(.minutes(1)))
    func playbackSpeedChangesDuration() async throws {
        let speaker = try #require(AudioDevices.scan().preview)
        let silence = VoiceBlock(samples: Array(repeating: 0, count: 24_000), rate: 24_000)
        var times = [Duration]()
        for speed in [0.75, 1, 1.5] {
            let engine = AVAudioEngine()
            let output = try Playback(device: speaker, rate: silence.rate, speed: speed, engine: engine)
            defer { output.stop() }
            let units = engine.attachedNodes.compactMap { $0 as? AVAudioUnitTimePitch }
            #expect(units.map(\.rate) == (speed == 1 ? [] : [Float(speed)]))
            let start = ContinuousClock.now
            try await output.enqueue(silence)
            try await output.drain()
            times.append(start.duration(to: .now))
        }
        print("Playback durations at 0.75, 1 and 1.5", times)
        #expect(times[0] > times[1] && times[1] > times[2])
    }

    @Test(.timeLimit(.minutes(1)), arguments: [Language.korean, .english])
    func translatedSpeechRoundTrip(source: Language) async throws {
        let target: Language = source == .korean ? .english : .korean
        try await roundTrip(source: source, target: target, voice: AppleVoice(target))
    }

    @Test(.timeLimit(.minutes(1)), .enabled(if: ProcessInfo.processInfo.environment["RELAY_PHONON_PACK"] != nil))
    func koreanToPhononRoundTrip() async throws {
        let pack = try #require(PhononPackTests.pack)
        try await roundTrip(source: .korean, target: .english, voice: PhononVoice(pack: pack, speaker: .zoey))
    }

    private func roundTrip(source: Language, target: Language, voice: any OutputVoice) async throws {
        let input = try await Example.make(source)
        let output = RecordedOutput()
        let recording = try SessionRecording(parent: URL(filePath: "/tmp"), source: source, target: target,
                                             voice: voice.identity, example: true)
        defer { try? FileManager.default.removeItem(at: recording.folder) }
        let recognizer = try await AppleRecognizer(language: source)
        recognizer.recording = recording
        let relay = try await Interpreter(recognizer: recognizer,
                                          translator: AppleTranslator(source: source, target: target),
                                          voice: voice, output: output)
        defer { relay.stop() }
        _ = try await voice.warmUp(target.example)
        let start = ContinuousClock.now
        var original = ""
        var translation = ""
        var synthesized = 0
        try await relay.run(Example.stream(input), recording: recording) { event in
            if case .preview = event { return }
            print(start.duration(to: .now), event)
            switch event {
            case let .confirmed(text): original += text
            case let .translation(_, text): translation += text
            case .synthesized: synthesized += 1
            default: break
            }
        }
        let keyword = target == .english ? "meeting" : "회의"
        #expect(original.lowercased().contains(source == .korean ? "회의" : "meeting"))
        #expect(translation.lowercased().contains(keyword))
        #expect(synthesized >= 1)
        #expect(output.drained)
        #expect(output.samples.contains { abs($0) > 0.05 })

        let savedOutput = try await checkRecording(recording, input: input, output: output,
                                                   voice: voice, synthesized: synthesized)
        // Transcribe the saved output PCM.
        let decoder = try await AppleRecognizer(language: target)
        let result = try Example.resample(savedOutput, rate: output.rate)
        var heard = ""
        try await decoder.recognize(Example.stream(result)) { if $0.isFinal { heard += $0.text } }
        print(target.rawValue, "audio decoded", heard)
        #expect(heard.lowercased().contains(keyword))
    }

    private func checkRecording(_ recording: SessionRecording, input: [Int16], output: RecordedOutput,
                                voice: any OutputVoice, synthesized: Int) async throws -> [Float] {
        let page = try await recording.finish().value
        #expect(page != nil)
        let data = input + [Int16](repeating: 0, count: inputRate)
        var savedOutput = [Float]()
        for number in 1...max(1, synthesized) {
            let entry = try loadRecord(number, in: recording.folder)
            #expect(entry.complete)
            #expect(entry.example)
            #expect(entry.voiceID == voice.identity.id)
            #expect(entry.voice == voice.identity.name)
            #expect(entry.outputSampleRate == output.rate)
            let sourceFile = try #require(entry.inputFile)
            let targetFile = try #require(entry.outputFile)
            let waveform = try samples(sourceFile, in: recording.folder)
            let reference = Array(data[Int(entry.startFrame)..<Int(entry.endFrame)])
            let originalMatches = waveform.map { Int16(($0 * 32768).rounded()) } == reference
            #expect(originalMatches, "Input frames: \(waveform.count) of \(reference.count)")
            savedOutput += try samples(targetFile, in: recording.folder)
        }
        let outputMatches = savedOutput == output.samples
        let mismatch = zip(savedOutput, output.samples).enumerated().first { $0.element.0 != $0.element.1 }
        #expect(outputMatches, "Output frames: \(savedOutput.count) of \(output.samples.count), mismatch \(String(describing: mismatch))")

        return savedOutput
    }

    @Test func chooseAnotherVoiceAndRejectWrongLanguage() async throws {
        let english = try AppleVoice(.english)
        let alternate = try #require(AppleVoice.choices(for: .english).first {
            $0.identifier != english.voice.identifier
        })
        let chosen = try AppleVoice(.english, identifier: alternate.identifier)
        #expect(chosen.voice.identifier == alternate.identifier)
        #expect(throws: RelayError.self) { try AppleVoice(.korean, identifier: alternate.identifier) }
        var sound = [Float]()
        for try await block in chosen.synthesize(Language.english.example) { sound += block.samples }
        #expect(sound.contains { abs($0) > 0.05 })
    }

    @Test(.timeLimit(.minutes(1)))
    func koreanQuestionKeepsItsPredicateAcrossShortPauses() async throws {
        let samples = try await koreanSpeech(["질문하실", "분", "계신가요?"], gap: inputRate / 2)
        let recognizer = try await AppleRecognizer(language: .korean)
        var lines = [String]()
        let buffer = Utterances(language: .korean, preview: { _ in }) { lines.append($0.text) }
        try await recognizer.recognize(Example.stream(samples), report: buffer.receive)
        buffer.flush()
        #expect(lines.count == 1)
        let question = try #require(lines.first)
        #expect(question.contains("질문") && question.contains("분") && question.contains("계신"))
    }

    @Test(.timeLimit(.minutes(1)))
    func continuousKoreanKeepsTheLastPredicateAndStartsSpeakingEarly() async throws {
        let samples = try await koreanSpeech([
            "이번 회의에서는 지난주에 논의한 내용을 다시 살펴보고 다음 달에 진행할 프로젝트의 계획을 함께 검토한 다음",
            "참석하신 분들의 의견을 모으겠습니다."
        ], gap: 0)
        let voice = try AppleVoice(.english)
        let output = RecordedOutput()
        let recording = try SessionRecording(parent: URL(filePath: "/tmp"), source: .korean, target: .english,
                                             voice: (voice.voice.name, voice.voice.identifier), example: true)
        defer { try? FileManager.default.removeItem(at: recording.folder) }
        let recognizer = try await AppleRecognizer(language: .korean)
        recognizer.recording = recording
        let relay = try await Interpreter(recognizer: recognizer,
                                          translator: AppleTranslator(source: .korean, target: .english),
                                          voice: voice, output: output)
        defer { relay.stop() }
        _ = try await voice.warmUp(Language.english.example)
        var lines = [String]()
        var translations = [String]()
        var firstAudio: Duration?
        let start = ContinuousClock.now
        try await relay.run(Example.stream(samples), recording: recording) { event in
            switch event {
            case let .confirmed(text): lines.append(text.filter(\.isLetter))
            case let .translation(_, text): translations.append(text)
            case .synthesized: firstAudio = firstAudio ?? start.duration(to: .now)
            default: break
            }
        }
        let latency = try #require(firstAudio)
        print("Continuous Korean", lines, translations, "first audio", latency)
        #expect(latency < .seconds(Double(samples.count) / Double(inputRate)))
        try #require(lines.count == 2)
        #expect(lines.first?.hasSuffix("살펴보고") == true)
        #expect(lines.last?.contains("참석하신분들의의견을모으겠습니다") == true)
        #expect(lines.joined().components(separatedBy: "살펴보고").count == 2)
        #expect(translations.count == lines.count)
        let tail = try #require(translations.last?.lowercased())
        #expect(["opinion", "feedback", "view"].contains(where: tail.contains))
        #expect(output.drained && output.samples.contains { abs($0) > 0.05 })
        _ = try await checkRecording(recording, input: samples, output: output,
                                     voice: voice, synthesized: lines.count)
        let first = try loadRecord(1, in: recording.folder)
        let second = try loadRecord(2, in: recording.folder)
        #expect(first.endFrame == second.startFrame)
    }

    private func koreanSpeech(_ parts: [String], gap: Int) async throws -> [Int16] {
        let voice = try AppleVoice(.korean)
        defer { voice.stop() }
        var samples = [Int16]()
        for part in parts {
            var audio = [Float]()
            var rate = 0.0
            for try await block in voice.synthesize(part) {
                rate = block.rate
                audio += block.samples
            }
            // Replace the voice's variable padding with a known gap.
            let pcm = try Example.resample(audio, rate: rate)
            let first = try #require(pcm.firstIndex { abs(Int($0)) > 160 })
            let last = try #require(pcm.lastIndex { abs(Int($0)) > 160 })
            samples += pcm[first...last]
            samples += Array(repeating: 0, count: gap)
        }
        return samples
    }

    @Test(.timeLimit(.minutes(1)))
    func repeatSpeechWithBackgroundNoise() async throws {
        let phrase = try await Example.make(.korean)
        let silence = [Int16](repeating: 0, count: inputRate)
        var seed: UInt32 = 0
        let samples = (phrase + silence + phrase + silence).map { sample -> Int16 in
            seed = seed &* 1664525 &+ 1013904223
            return Int16(clamping: Int(sample) + Int(seed % 1001) - 500)
        }
        let recognizer = try await AppleRecognizer(language: .korean)
        let start = ContinuousClock.now
        var confirmations = [Duration]()
        try await recognizer.recognize(Example.stream(samples)) { result in
            if result.isFinal && result.text.contains("회의") {
                confirmations.append(start.duration(to: .now))
            }
        }
        print("Two utterances confirmed at", confirmations)
        #expect(confirmations.count == 2)
        let first = try #require(confirmations.first)
        #expect(first < .seconds(Double(samples.count) / Double(inputRate)))
    }

    @Test(.timeLimit(.minutes(1)))
    func sameDeviceEngineStopBeforeSpeechDoesNotEndTheSession() async throws {
        let speaker = try #require(AudioDevices.scan().preview)
        let engine = AVAudioEngine()
        let output = try Playback(device: speaker, rate: 22_050, engine: engine)
        defer { output.stop() }
        let silence = VoiceBlock(samples: Array(repeating: 0, count: 1024), rate: 22_050)
        var played = 0
        for _ in 0..<2 {
            // A headset can switch hardware formats after capture opens or between lines.
            engine.stop()
            try #require(!engine.isRunning)
            try await output.enqueue(silence) { played += 1 }
            try await output.drain()
            #expect(engine.isRunning)
            #expect(engine.outputNode.auAudioUnit.deviceID == speaker.object)
        }
        #expect(played == 2)
        output.stop()
        await #expect(throws: RelayError.deviceChanged) { try await output.enqueue(silence) }
        #expect(!engine.isRunning)
    }

    @Test(.timeLimit(.minutes(1)))
    func restartingTheEngineDoesNotAcknowledgeDiscardedAudio() async throws {
        let speaker = try #require(AudioDevices.scan().preview)
        let engine = AVAudioEngine()
        let output = try Playback(device: speaker, rate: 22_050, engine: engine)
        defer { output.stop() }
        var played = [Int]()
        try await output.enqueue(VoiceBlock(samples: Array(repeating: 0, count: 11_025), rate: 22_050)) {
            played.append(1)
        }
        engine.stop()
        try await output.enqueue(VoiceBlock(samples: Array(repeating: 0, count: 1024), rate: 22_050)) {
            played.append(2)
        }
        try await output.drain()
        #expect(played == [2])
    }

    @Test(.timeLimit(.minutes(1)))
    func playSilenceThroughSelectedPhysicalDevice() async throws {
        let devices = AudioDevices.scan()
        let speaker = try #require(devices.preview)
        let player = try Playback(device: speaker, rate: 22_050)
        defer { player.stop() }
        let silence = VoiceBlock(samples: [Float](repeating: 0, count: 256), rate: 22_050)
        var completed = 0
        for _ in 0..<48 { try await player.enqueue(silence) { completed += 1 } }
        try await player.drain()
        #expect(completed == 48)
        player.stop()
        await #expect(throws: RelayError.deviceChanged) { try await player.enqueue(silence) }
        #expect(AudioDevices.scan().defaultOutput == devices.defaultOutput)
    }
}
