import Foundation

// Input is signed 16-bit mono PCM at 16 kHz. Each block owns its samples.
typealias AudioInput = AsyncThrowingStream<[Int16], Error>
let inputRate = 16_000
let blockSize = 640

struct Transcript: Sendable {
    let text: String
    let startFrame: Int64
    let endFrame: Int64
    let isFinal: Bool
    let endsClause: Bool

    init(text: String, startFrame: Int64 = 0, endFrame: Int64, isFinal: Bool, endsClause: Bool = false) {
        self.text = text
        self.startFrame = startFrame
        self.endFrame = endFrame
        self.isFinal = isFinal
        self.endsClause = endsClause
    }
}

struct VoiceBlock: Sendable {
    var cloneChunkTime: Duration? = nil
    let samples: [Float]
    let rate: Double
}

@MainActor protocol Recognizing {
    var language: Language { get }
    func recognize(_ input: AudioInput, report: @escaping @MainActor (Transcript) -> Void) async throws
}

@MainActor protocol RecordingRecognizer: Recognizing, AnyObject {
    var recording: SessionRecording? { get set }
}

@MainActor protocol Translating {
    func translate(_ text: String) async throws -> String
}

@MainActor protocol Synthesizing {
    func synthesize(_ text: String) -> AsyncThrowingStream<VoiceBlock, Error>
    func stop()
}

protocol OutputVoice: Synthesizing {
    var identity: (name: String, id: String) { get }
}

extension OutputVoice {
    // Load the target voice before capture without sending warm-up audio to the player.
    func warmUp(_ example: String) async throws -> Double {
        var rate: Double?
        for try await block in synthesize(example) {
            try Task.checkCancellation()
            rate = block.rate
        }
        try Task.checkCancellation()
        guard let rate else { throw RelayError.noVoice }
        return rate
    }
}

typealias Played = @MainActor @Sendable () -> Void

@MainActor protocol AudioOutput {
    func enqueue(_ block: VoiceBlock, played: Played?) async throws
    func drain() async throws
    func stop()
}

enum RelayEvent: Equatable {
    case preview(String)
    case confirmed(String)
    case translation(String, String)
    case synthesized(milliseconds: Int)
}

@MainActor
struct Interpreter {
    let recognizer: any Recognizing
    let translator: any Translating
    let voice: any Synthesizing
    let output: any AudioOutput

    private struct Line {
        let original: String
        let confirmedAt: ContinuousClock.Instant
        let clip: ReviewClip?
    }

    func run(_ input: AudioInput, recording: SessionRecording? = nil,
             report: @escaping @MainActor (RelayEvent) -> Void) async throws {
        // ASR keeps listening while one ordered consumer translates and queues speech.
        let (lines, sink) = AsyncThrowingStream.makeStream(
            of: Line.self, bufferingPolicy: .bufferingOldest(4)
        )
        let producer = Task {
            let utterances = Utterances(language: recognizer.language, preview: { report(.preview($0)) }) { result in
                report(.confirmed(result.text))
                let line = Line(original: result.text, confirmedAt: .now, clip: recording?.begin(result))
                if case .dropped = sink.yield(line) {
                    sink.finish(throwing: RelayError.overload)
                }
            }
            defer { utterances.cancel() }
            do {
                try await withTaskCancellationHandler {
                    try await recognizer.recognize(input, report: utterances.receive)
                } onCancel: {
                    // A recognizer may still be closing when the pending timer expires.
                    Task { @MainActor in utterances.cancel() }
                }
                try Task.checkCancellation()
                utterances.flush()
                sink.finish()
            } catch {
                sink.finish(throwing: error)
            }
        }
        defer { producer.cancel() }
        try await withTaskCancellationHandler {
            try await speak(lines, report: report)
        } onCancel: {
            producer.cancel()
        }
    }

    private func speak(_ lines: AsyncThrowingStream<Line, Error>,
                       report: @MainActor (RelayEvent) -> Void) async throws {
        var hasSpeech = false
        for try await line in lines {
            try Task.checkCancellation()
            guard line.confirmedAt.duration(to: .now) < .seconds(8) else { throw RelayError.overload }
            let text = try await translator.translate(line.original).trimmingCharacters(in: .whitespacesAndNewlines)
            try Task.checkCancellation()
            guard !text.isEmpty else { throw RelayError("번역된 내용이 없습니다.") }
            line.clip?.translation = text
            report(.translation(line.original, text))

            var first = true
            for try await block in voice.synthesize(text) {
                try Task.checkCancellation()
                guard !block.samples.isEmpty else { continue }
                try await output.enqueue(block, played: line.clip?.receipt(for: block))
                try Task.checkCancellation()
                if first {
                    first = false
                    let ms = Int((line.confirmedAt.duration(to: .now) / .milliseconds(1)).rounded())
                    line.clip?.latency = ms
                    report(.synthesized(milliseconds: ms))
                }
            }
            try Task.checkCancellation()
            guard !first else { throw RelayError.noVoice }
            line.clip?.synthesisEnded()
            hasSpeech = true
        }
        try Task.checkCancellation()
        guard hasSpeech else { throw RelayError.noSpeech }
        try await output.drain()
    }

    func stop() {
        voice.stop()
        output.stop()
    }
}
