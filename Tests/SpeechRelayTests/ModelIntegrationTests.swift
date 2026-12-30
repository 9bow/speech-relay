import AVFoundation
import Speech
import Testing
@testable import SpeechRelay

@MainActor
@Suite(.serialized)
struct ModelIntegrationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RELAY_INTEGRATION"] == "1"))
    func highFidelityTranslation() async throws {
        guard TranslationModel.supportsHighFidelity else { return }
        let translator = try await AppleTranslator(source: .korean, target: .english, model: .highFidelity)
        let translation = try await translator.translate(Language.korean.example)
        #expect(translation.lowercased().contains("meeting"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RELAY_DICTATION_TEST"] == "1"),
          .timeLimit(.minutes(1)))
    func appleDictationWithContext() async throws {
        let settings = ModelSettings(recognition: .dictation, keywords: "meeting\nSpeech Relay")
        let recognizer = try await AppleRecognizer(language: .english, settings: settings)
        var finals = [Transcript]()
        let samples = try await Example.make(.english)
        try await recognizer.recognize(Example.stream(samples)) { if $0.isFinal { finals.append($0) } }
        #expect(finals.map(\.text).joined(separator: " ").lowercased().contains("meeting"))
        #expect(finals.allSatisfy { $0.endFrame > $0.startFrame })
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RELAY_MLX_MODELS"] != nil),
          .timeLimit(.minutes(1)))
    func corruptedCopyIsRejectedBeforeUseAndDeletionIsScoped() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["RELAY_MLX_MODELS"])
        let original = ModelLibrary(root: URL(filePath: path))
        let id = TranslationModel.qwenSmall.rawValue
        let source = try #require(original.installed(id))
        let root = URL(filePath: "/tmp").appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let library = ModelLibrary(root: root)
        let parent = root.appending(path: "Models").appending(path: source.deletingLastPathComponent().lastPathComponent)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.copyItem(at: source, to: parent.appending(path: source.lastPathComponent))
        let copy = try #require(library.installed(id))
        let config = copy.appending(path: "config.json")
        var data = try Data(contentsOf: config)
        data[0] ^= 1
        try data.write(to: config)
        #expect(library.installed(id) != nil)
        await #expect(throws: RelayError.self) { _ = try await library.verifiedDirectory(id) }
        try Data().write(to: config)
        #expect(library.installed(id) == nil)
        let other = root.appending(path: "transcript.txt")
        try Data().write(to: other)
        try await library.delete(id)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
        #expect(original.installed(id) != nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RELAY_MLX_MODELS"] != nil),
          .timeLimit(.minutes(2)), arguments: [RecognitionModel.qwen4, .qwen6])
    func offlineKoreanRelay(recognition: RecognitionModel) async throws {
        let path = try #require(ProcessInfo.processInfo.environment["RELAY_MLX_MODELS"])
        let library = ModelLibrary(root: URL(filePath: path))
        let settings = ModelSettings(recognition: recognition, translation: recognition == .qwen4 ? .qwenSmall : .qwenLarge,
                                     keywords: "회의\nSpeech Relay")
        let recognizer = try await settings.makeRecognizer(source: .korean, library: library)
        let translator = try await settings.makeTranslator(source: .korean, target: .english, library: library)
        let voice = try AppleVoice(.english)
        let output = RecordedOutput()
        let recording = try SessionRecording(parent: URL(filePath: "/tmp"), source: .korean, target: .english,
                                             voice: voice.identity, example: true, models: settings, saveText: true)
        recognizer.recording = recording
        let interpreter = Interpreter(recognizer: recognizer, translator: translator, voice: voice, output: output)
        defer {
            interpreter.stop()
            try? FileManager.default.removeItem(at: recording.folder)
        }
        let korean = try await Example.make(.korean)
        var lines = [String]()
        var translations = [String]()
        let start = ContinuousClock.now
        try await interpreter.run(Example.stream(korean), recording: recording) { event in
            switch event {
            case .confirmed(let original): lines.append(original)
            case .translation(_, let text): translations.append(text)
            case .synthesized(let ms): print(recognition, "queued after confirmation", ms, "ms")
            default: break
            }
        }
        print(recognition, lines, translations, start.duration(to: .now))
        #expect(lines.joined().contains("회의"))
        #expect(translations.joined().lowercased().contains("meeting"))
        #expect(!translations.joined().contains("<think>"))
        #expect(lines.count == translations.count)
        #expect(output.drained && output.samples.contains { abs($0) > 0.05 })
        _ = try await recording.finish().value
        let first = try loadRecord(1, in: recording.folder)
        #expect(first.inputFile != nil && first.outputFile != nil)
        #expect(first.recognitionModel == recognition.rawValue)
        #expect(first.translationModel == settings.translation.rawValue)
        #expect(first.endFrame > first.startFrame)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RELAY_MLX_MODELS"] != nil &&
                   ProcessInfo.processInfo.environment["RELAY_PUBLIC_MIC_TEST"] == "1" &&
                   ProcessInfo.processInfo.environment["RELAY_INTEGRATION"] == "1"),
          .timeLimit(.minutes(2)))
    func switchBetweenAppleAndMLXOnOneMeetingRoute() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["RELAY_MLX_MODELS"])
        let model = SessionModel(defaults: MemoryDefaults(), phononPack: PhononPackTests.pack,
                                 library: ModelLibrary(root: URL(filePath: path)), readerIsRunning: { _ in true })
        let root = URL(filePath: "/tmp").appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            model.shutdown()
            try? FileManager.default.removeItem(at: root)
        }
        model.enableMicrophone()
        let mic = try #require(model.virtualMic)
        try #require(!mic.isInUse, "Close other microphone listeners before testing")
        for selection in [ModelSettings(recognition: .qwen4), ModelSettings(translation: .qwenLarge)] {
            model.applySettings(voiceID: model.voiceID, recordingFolder: root, models: selection,
                                saveAudio: false, saveText: true)
            let previous = model.lastReview
            model.start(.meetingExample)
            model.applySettings(voiceID: "", recordingFolder: nil, models: .init())
            #expect(model.models == selection)
            for _ in 0..<450 where model.active { try await Task.sleep(for: .milliseconds(100)) }
            try #require(!model.active && model.message == nil, "\(model.message ?? "Session timed out")")
            try mic.verify()
            let original = try #require(model.lastReview)
            #expect(original != previous && original.lastPathComponent == "transcript.txt")
            #expect(try String(contentsOf: original, encoding: .utf8).contains("회의"))
            let translated = original.deletingLastPathComponent().appending(path: "translation.txt")
            #expect(try String(contentsOf: translated, encoding: .utf8).lowercased().contains("meeting"))
            let queued = try #require(model.diagnostics.entries.last { $0.event == .queued })
            #expect(queued.recognition == selection.recognition.rawValue)
            #expect(queued.translation == selection.translation.rawValue)
            #expect(queued.milliseconds != nil && queued.hasReader)
            #expect(model.diagnostics.entries.last?.event == .stopped)
        }
    }
}
