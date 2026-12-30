import Foundation
import OSTDownloader
import Testing
@testable import SpeechRelay

private actor DelayedCancellation: FileDownloading {
    private(set) var attempts = 0

    func download(request: URLRequest, destination: URL, resumeDataURL: URL,
                  progress: @escaping @Sendable (Int64, Int64) -> Void) async throws {
        attempts += 1
        if attempts == 1 {
            do { try await Task.sleep(for: .seconds(5)) }
            catch {
                // Simulate URLSession still saving resume data after the cancel call returns.
                await Task { try? await Task.sleep(for: .milliseconds(100)) }.value
                throw error
            }
        }
        throw URLError(.notConnectedToInternet)
    }
}

@MainActor
struct ModelSettingsTests {
    @Test func defaultsPreserveExistingVoicesAndAppleModels() {
        let store = MemoryDefaults()
        store.set(["en-US": "saved-voice"], forKey: "voices")
        let model = SessionModel(defaults: store)
        #expect(model.voiceID == "saved-voice")
        #expect(model.models == ModelSettings())
        #expect(!model.savesAudio && !model.savesText)
        #expect(model.diagnostics.entries.isEmpty)
    }

    @Test func choicesFollowSourceAndTranslationDirectionAfterRelaunch() {
        let store = MemoryDefaults()
        let model = SessionModel(defaults: store)
        let settings = ModelSettings(recognition: .qwen4, translation: .qwenLarge, keywords: "  PyTorch\npytorch\nSpeech   Relay")
        model.applySettings(voiceID: "", recordingFolder: URL(filePath: "/tmp"), models: settings,
                            saveAudio: false, saveText: true)
        #expect(model.savesText && !model.savesAudio)
        model.target = .japanese
        #expect(model.models.recognition == .qwen4)
        #expect(model.models.translation == .lowLatency)
        #expect(model.models.terms == ["PyTorch", "Speech Relay"])
        model.source = .english
        model.target = .korean
        #expect(model.models == ModelSettings())
        model.applySettings(voiceID: "", recordingFolder: nil,
                            models: ModelSettings(recognition: .dictation, keywords: "English"))
        let reopened = SessionModel(defaults: store)
        #expect(reopened.models.recognition == .qwen4)
        #expect(reopened.models.translation == .qwenLarge)
        #expect(reopened.models.keywords == "PyTorch\nSpeech Relay")
        #expect(reopened.recordingFolder == nil && !reopened.savesText && !reopened.savesAudio)
        #expect(reopened.diagnostics.entries.isEmpty)
        reopened.source = .english
        reopened.target = .korean
        #expect(reopened.models.recognition == .dictation)
        #expect(reopened.models.terms == ["English"])
    }

    @Test func defaultsIgnoreUnknownProvidersAndKeepSupportedSelections() {
        let values = ["asr.ko-KR": "retired", "mt.ko-KR.en-US": "offline-v1", "terms.ko-KR": "macOS"]
        let settings = ModelSettings.load(from: values, source: .korean, target: .english)
        #expect(settings.recognition == .speech && settings.translation == .lowLatency)
        #expect(settings.terms == ["macOS"] && settings.activeTerms.isEmpty)
    }

    @Test(arguments: RecognitionModel.allCases)
    func termsAreNormalizedOnlyForSupportedRecognizers(_ engine: RecognitionModel) {
        let settings = ModelSettings(recognition: engine, keywords: "\n AI  \r\n  ai\n음성\t인식\n\nSpeech   Relay \n")
        #expect(settings.terms == ["AI", "음성 인식", "Speech Relay"])
        #expect(settings.activeTerms == (engine == .speech ? [] : settings.terms))
    }

    @Test func limitsVocabularyAndAllowsClearingIt() {
        var s = ModelSettings(recognition: .dictation, keywords: (0...150).map { "Word-\($0)" }.joined(separator: "\n"))
        #expect(s.terms.count == 100 && s.terms.last == "Word-99")
        s.keywords = String(repeating: "가", count: 4200)
        #expect(s.activeTerms.first?.count == 4000)
        s.keywords = " \r\n\n"
        #expect(s.activeTerms.isEmpty)
    }

    @Test func compatiblePairMatrixAndMixedProviders() {
        for source in Language.allCases {
            for target in Language.allCases where source != target {
                let supported: [Language] = [.korean, .english, .japanese, .chinese]
                let asr = ModelSettings(recognition: .qwen6)
                let mt = ModelSettings(translation: .qwenSmall)
                #expect((asr.issue(source: source, target: target) == nil) == supported.contains(source))
                #expect((mt.issue(source: source, target: target) == nil) ==
                        (supported.contains(source) && supported.contains(target)))
                #expect(ModelSettings().issue(source: source, target: target) == nil)
            }
        }
    }

    @Test func bundledCatalogOffersOnlyTheFourSelectableModels() throws {
        let library = ModelLibrary()
        let asr = RecognitionModel.allCases.filter(\.isMLX).map(\.rawValue)
        let translation = TranslationModel.allCases.filter(\.isMLX).map(\.rawValue)
        #expect(library.catalog.models.count == 4)
        #expect(Set(library.catalog.models.map(\.id)) == Set(asr + translation))
        for descriptor in library.catalog.models {
            #expect(descriptor.files.reduce(Int64(0)) { $0 + $1.bytes } == descriptor.downloadBytes)
            #expect(descriptor.license.spdxID == "Apache-2.0")
            #expect((descriptor.task == .transcription) == asr.contains(descriptor.id))
            #expect((descriptor.task == .translation) == translation.contains(descriptor.id))
            #expect(descriptor.files.contains { $0.path == "model.safetensors" })
            #expect(descriptor.files.allSatisfy { $0.sha256.count == 64 })
        }
    }

    @Test func unknownAndMissingModelsFailClosedWithoutDownloading() async throws {
        let root = URL(filePath: "/tmp").appending(path: UUID().uuidString)
        let library = ModelLibrary(root: root)
        let s = ModelSettings(recognition: .qwen4, translation: .qwenSmall)
        await #expect(throws: RelayError.self) { try await library.download("../../unknown") { _ in } }
        await #expect(throws: RelayError.self) { try await library.delete("../other") }
        await #expect(throws: RelayError.self) {
            _ = try await s.makeRecognizer(source: .korean, library: library)
        }
        await #expect(throws: RelayError.self) {
            _ = try await s.makeTranslator(source: .korean, target: .english, library: library)
        }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func cancelledDownloadDoesNotStartAnInstall() async {
        let root = URL(filePath: "/tmp").appending(path: UUID().uuidString)
        let library = ModelLibrary(root: root)
        let task = Task { try await library.download(RecognitionModel.qwen6.rawValue) { _ in } }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test(.timeLimit(.minutes(1)))
    func immediateRetryGetsANewDownloadAfterCancellation() async {
        let root = URL(filePath: "/tmp").appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let downloader = DelayedCancellation()
        let library = ModelLibrary(root: root, downloader: downloader)
        let id = TranslationModel.qwenSmall.rawValue
        let first = Task {
            try await library.download(id) { status in
                if status.phase == .downloading { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await first.value }
        await #expect(throws: RelayError.self) { try await library.download(id) { _ in } }
        #expect(await downloader.attempts == 2)
        #expect(library.installed(id) == nil)
    }

    @Test func diagnosticExportExcludesPrivateStringsAndHasBoundedHistory() throws {
        let model = SessionModel(defaults: MemoryDefaults())
        let url = URL(filePath: "/tmp").appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        model.applySettings(voiceID: "private-personal-voice", recordingFolder: URL(filePath: "/tmp/private-location"),
                            models: ModelSettings(recognition: .qwen6, keywords: "private-vocabulary"))
        model.microphoneID = "private-device"
        for i in 0..<205 { model.note(.queued, milliseconds: i) }
        model.note(.failed, error: NSError(domain: "private-domain", code: 123, userInfo: [
            NSLocalizedDescriptionKey: "private-transcript"
        ]))
        #expect(model.diagnostics.entries.count == 200)
        #expect(model.diagnostics.entries.first?.milliseconds == 6)
        try model.diagnostics.write(to: url)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(!text.contains("private-"))
        #expect(text.contains(RecognitionModel.qwen6.rawValue))
        let json = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let events = try #require(json["events"] as? [[String: Any]])
        #expect(events.count == 200)
        #expect(events.last?["errorCode"] as? Int == 123)
        #expect(events.last?["failure"] as? String == "other")
        model.clearDiagnostics()
        #expect(model.diagnostics.entries.isEmpty)
    }

    @Test func diagnosticsDistinguishKnownFailuresWithoutRetainingMessages() {
        let model = SessionModel(defaults: MemoryDefaults())
        for error in [RelayError.noReader, .deviceChanged, .missingModel, .invalidModel, RelayError("private")] {
            model.note(.failed, error: error)
        }
        #expect(model.diagnostics.entries.compactMap(\.failure) == [
            .noReader, .deviceChanged, .missingModel, .invalidModel, .other
        ])
    }
}
