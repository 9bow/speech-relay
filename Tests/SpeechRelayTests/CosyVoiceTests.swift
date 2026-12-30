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
