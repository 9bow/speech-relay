import Foundation
import OSTCore
import OSTMLX

extension ModelSettings {
    // MLX terminates the process if its Metal library is absent, e.g. after a bare swift build.
    private func checkMetalLibrary() throws {
        let bundle = Bundle(for: MLXRecognizer.self)
        let candidates = [
            bundle.executableURL?.deletingLastPathComponent().appending(path: "mlx.metallib"),
            bundle.resourceURL?.appending(path: "mlx-swift_Cmlx.bundle/default.metallib")
        ]
        guard candidates.compactMap({ $0 }).contains(where: { FileManager.default.isReadableFile(atPath: $0.path) })
        else { throw RelayError("MLX 실행 파일이 없습니다. 배포 앱을 다시 설치하거나 scripts/build.sh로 빌드하세요.") }
    }

    @MainActor
    func makeRecognizer(source: Language, library: ModelLibrary) async throws -> any RecordingRecognizer {
        if !recognition.isMLX { return try await AppleRecognizer(language: source, settings: self) }
        let directory = try await library.verifiedDirectory(recognition.rawValue)
        try Task.checkCancellation()
        try checkMetalLibrary()
        return try await MLXRecognizer(source: source, directory: directory, terms: activeTerms)
    }

    @MainActor
    func makeTranslator(source: Language, target: Language, library: ModelLibrary) async throws -> any Translating {
        if !translation.isMLX { return try await AppleTranslator(source: source, target: target, model: translation) }
        let directory = try await library.verifiedDirectory(translation.rawValue)
        try Task.checkCancellation()
        try checkMetalLibrary()
        return try await MLXTranslator(source: source, target: target, directory: directory)
    }
}

@MainActor
private final class MLXTranslator: Translating {
    private let adapter = Qwen3TranslationAdapter()
    private let source: SupportedLanguage
    private let target: SupportedLanguage

    init(source: Language, target: Language, directory: URL) async throws {
        guard let from = source.mlxLanguage, let to = target.mlxLanguage, from != to
        else { throw RelayError("Qwen3 번역에서 지원하는 언어를 선택해 주세요.") }
        self.source = from
        self.target = to
        try await adapter.loadModel(at: directory)
        try await adapter.prepare(source: from, target: to)
    }

    func translate(_ text: String) async throws -> String {
        let request = TranslationRequest(segmentID: UUID(), sourceLanguage: source, targetLanguage: target,
                                         sourceText: text, isFinal: true)
        return try await adapter.translate(request).translatedText
    }
}

@MainActor
private final class MLXRecognizer: RecordingRecognizer {
    let language: Language
    weak var recording: SessionRecording?
    private let adapter = Qwen3ASRAdapter()

    init(source: Language, directory: URL, terms: [String]) async throws {
        guard let lang = source.mlxLanguage else { throw RelayError("Qwen3에서 지원하는 입력 언어를 선택해 주세요.") }
        language = source
        try await adapter.prepare(configuration: .init(
            sourceMode: .fixed(lang), chineseScriptPreference: .simplified, modelDirectory: directory,
            endpointSilenceSeconds: 0.5, vocabulary: terms
        ))
    }

    func recognize(_ input: AudioInput, report: @escaping @MainActor (Transcript) -> Void) async throws {
        let (chunks, sink) = AsyncStream.makeStream(of: PCMChunk.self, bufferingPolicy: .bufferingOldest(64))
        let events = await adapter.transcribe(chunks)
        var frames: Int64 = 0
        var inputError: Error?
        let feed = Task {
            defer { sink.finish() }
            do {
                for try await samples in input {
                    try Task.checkCancellation()
                    guard !samples.isEmpty else { continue }
                    recording?.appendInput(samples)
                    let chunk = PCMChunk(samples: samples.map { Float($0) / 32_768 },
                                         startTime: .seconds(Double(frames) / Double(inputRate)))
                    frames += Int64(samples.count)
                    if case .dropped = sink.yield(chunk) { throw RelayError.overload }
                }
            } catch { inputError = error }
        }
        defer { feed.cancel(); sink.finish() }
        do {
            for try await event in events {
                try Task.checkCancellation()
                if let inputError { throw inputError }
                guard let segment = event.segment else { continue }
                let start = Int64((segment.startTime / .seconds(1) * Double(inputRate)).rounded())
                let end = segment.endTime.map { Int64(($0 / .seconds(1) * Double(inputRate)).rounded()) } ?? frames
                report(Transcript(text: segment.sourceText, startFrame: start, endFrame: min(end, frames),
                                  isFinal: segment.isFinal))
            }
            try Task.checkCancellation()
            if let inputError { throw inputError }
            await adapter.finish()
        } catch {
            feed.cancel()
            sink.finish()
            await adapter.stop()
            throw error
        }
    }
}
