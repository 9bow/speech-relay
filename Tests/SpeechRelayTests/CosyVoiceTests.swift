import AVFoundation
import Testing
@testable import SpeechRelay

@MainActor
struct CosyVoiceTests {
    @Test func englishInstructionOnlyForKoreanPersonalReferences() {
        let personal = CosyVoice.personal
        let standard = "You are a helpful assistant."
        #expect(CosyVoice.instruction(id: personal, source: .korean, target: .english) == "Speak clearly in English.")
        #expect(CosyVoice.instruction(id: personal, source: .english, target: .korean) == standard)
        #expect(CosyVoice.instruction(id: personal, source: .japanese, target: .english) == standard)
        for speaker in PhononSpeaker.allCases {
            #expect(CosyVoice.instruction(id: CosyVoice.preset(speaker), source: .korean, target: .english) == standard)
        }
    }

    @Test func alignedPromptKeepsTheSpeakerAndFallsBackForSilence() {
        let audio = [Float](repeating: 0.1, count: 10_000)
        #expect(CosyVoice.promptStart(tokens: 251, frames: 501, samples: audio, rate: 1000) == 176)
        #expect(CosyVoice.promptStart(tokens: 75, frames: 150, samples: audio, rate: 1000) == 0)
        #expect(CosyVoice.promptStart(tokens: 191, frames: 300, samples: audio, rate: 1000) == 0)
        let quiet = audio + [Float](repeating: 0, count: 3000)
        #expect(CosyVoice.promptStart(tokens: 325, frames: 650, samples: quiet, rate: 1000) == 0)
    }

    @Test func sentencePlaybackKeepsShortFragmentsAndNumbers() {
        let first = "Hello. Our revenue increased by 12.5 percent."
        let second = "Please review the report by Friday."
        #expect(CosyVoice.sentences(first + " " + second) == [first, second])
        #expect(CosyVoice.sentences("Yes. Thank you.") == ["Yes. Thank you."])
        #expect(CosyVoice.sentences(second) == [second])
    }

    @Test func cloneReserveIsBoundedAndAccountsForPlaybackSpeed() {
        #expect(Playback.cloneReserve(chunkTime: .milliseconds(500), speed: 1) == .milliseconds(220))
        #expect(Playback.cloneReserve(chunkTime: .seconds(3), speed: 1) == .seconds(2))
        #expect(Playback.cloneReserve(chunkTime: .milliseconds(750), speed: 1.5) > .milliseconds(220))
    }

    #if COSY_STREAM
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RELAY_COSY_KOREAN_WAV"] != nil))
    func incrementalEnglishClone() async throws {
        let env = ProcessInfo.processInfo.environment
        let root = try #require(env["RELAY_COSY_ROOT"])
        let wav = try #require(env["RELAY_COSY_KOREAN_WAV"])
        let pack = CosyPack(root: URL(filePath: root).appending(path: "CosyVoice3-MLX-v2"))
        let voice = try CosyVoice(pack: pack, id: CosyVoice.personal, phonon: nil,
                                  recording: URL(filePath: wav), source: .korean, target: .english)
        defer { voice.stop() }
        var samples = [Float]()
        var sizes = [Int]()
        for try await block in voice.synthesize("Please send the report by Wednesday afternoon.") {
            #expect(block.rate == 24_000)
            #expect(block.cloneChunkTime != nil)
            sizes.append(block.samples.count)
            samples += block.samples
        }
        #expect(samples.allSatisfy { $0.isFinite })
        #expect(samples.contains { abs($0) > 0.01 })
        // The first 17 tokens end partway through an 80 ms block, before the final tail.
        #expect(sizes.count > 11)
        #expect(sizes.dropLast().contains { $0 < 1920 })
    }
    #endif

    @Test func missingPackDoesNotDownloadOrFallBack() throws {
        let root = URL(filePath: "/tmp").appending(path: UUID().uuidString)
        let model = SessionModel(defaults: MemoryDefaults(), library: ModelLibrary(root: root))
        #expect(!model.cosyPack.ready)
        for speaker in PhononSpeaker.allCases {
            #expect(throws: RelayError.cosy) {
                try model.outputVoice(identifier: CosyVoice.preset(speaker))
            }
        }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func personalReferenceFollowsTargetAndClearsOnReplacement() {
        let store = MemoryDefaults()
        let url = URL(filePath: "/tmp/my voice.wav")
        let model = SessionModel(defaults: store)
        model.applySettings(voiceID: CosyVoice.personal, recordingFolder: nil, reference: url)
        let reopened = SessionModel(defaults: store)
        #expect(reopened.voiceID == CosyVoice.personal)
        #expect(reopened.referenceURL == url)
        reopened.target = .korean
        #expect(reopened.referenceURL == nil)
        reopened.target = .english
        reopened.applySettings(voiceID: "", recordingFolder: nil)
        #expect(reopened.referenceURL == nil)
    }

    @Test func referenceRejectsSilenceAndInvalidLength() throws {
        let url = URL(filePath: "/tmp").appending(path: UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        func write(_ seconds: Int, level: Float) throws {
            let frames = AVAudioFrameCount(seconds * 16_000)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            buffer.frameLength = frames
            buffer.floatChannelData?[0].update(repeating: level, count: Int(frames))
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
            file.close()
        }
        try write(2, level: 0.1)
        #expect(throws: RelayError.audioFormat) { try CosyReference.recording(url) }
        try write(31, level: 0.1)
        #expect(throws: RelayError.audioFormat) { try CosyReference.recording(url) }
        try write(3, level: 0)
        #expect(throws: RelayError.noSpeech) { try CosyReference.recording(url) }
        try write(3, level: 0.1)
        let reference = try CosyReference.recording(url)
        #expect(reference.rate == 16_000)
        #expect(reference.audio.count == 3 * 16_000 * 4)
        #expect(reference.transcript == nil)
    }

    @Test func cancellingAtFirstProgressDoesNotDownload() async throws {
        let pack = CosyPack(root: URL(filePath: "/tmp").appending(path: UUID().uuidString))
        let task = Task {
            try await pack.install { progress in
                #expect(progress.verified == 0)
                #expect(progress.total == 14)
                #expect(progress.file == "config.json")
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: pack.root.path))
    }

    @Test func missingWeightsFailOfflineVerification() throws {
        let pack = CosyPack(root: URL(filePath: "/tmp").appending(path: UUID().uuidString))
        #expect(!pack.ready)
        #expect(throws: RelayError.cosy) { try pack.verify() }
        #expect(!FileManager.default.fileExists(atPath: pack.root.path))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RELAY_COSY_ROOT"] != nil))
    func installAndSynthesizeOffline() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["RELAY_COSY_ROOT"])
        let model = SessionModel(defaults: MemoryDefaults(), phononPack: PhononPackTests.pack,
                                 library: ModelLibrary(root: URL(filePath: path)))
        if !model.cosyPack.ready { try await model.cosyPack.install() }
        let voice = try model.outputVoice(identifier: CosyVoice.preset(.zoey))
        defer { voice.stop() }
        #expect(try await voice.warmUp(Language.english.example) == 24_000)
        var samples = [Float]()
        for try await block in voice.synthesize("Please check the meeting schedule for tomorrow.") {
            samples += block.samples
        }
        #expect(samples.count > 12_000)
        #expect(samples.contains { abs($0) > 0.01 })
        voice.stop()

        // Exercise the personal WAV path without ever opening a microphone.
        let url = URL(filePath: path).appending(path: UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1))
        let source = try model.outputVoice(identifier: PhononSpeaker.easton.id)
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            for try await block in source.synthesize("Welcome to our meeting. Let's take a few minutes to review our plans for today.") {
                let frames = AVAudioFrameCount(block.samples.count)
                let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
                buffer.frameLength = frames
                buffer.floatChannelData?[0].update(from: block.samples, count: block.samples.count)
                try file.write(from: buffer)
            }
            file.close()
        }
        model.source = .english
        model.target = .korean
        let clone = try model.outputVoice(identifier: CosyVoice.personal, reference: url)
        defer { clone.stop() }
        #expect(try await clone.warmUp(Language.korean.example) == 24_000)
    }
}
