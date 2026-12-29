import Foundation
import Testing
@testable import SpeechRelay

@MainActor
private struct Script: Recognizing {
    let results: [Transcript]

    func recognize(_ input: AudioInput, report: @escaping @MainActor (Transcript) -> Void) async throws {
        for result in results { report(result) }
    }
}

@MainActor
private final class TestModels: Translating, Synthesizing {
    var requests: [String] = []
    var spoken: [String] = []
    var translation: String?
    var onTranslate: (() async -> Void)?
    var stopped = false

    func translate(_ text: String) async throws -> String {
        requests.append(text)
        await onTranslate?()
        return translation ?? text.uppercased()
    }

    func synthesize(_ text: String) -> AsyncThrowingStream<VoiceBlock, Error> {
        spoken.append(text)
        return AsyncThrowingStream { sink in
            sink.yield(VoiceBlock(samples: [Float(spoken.count)], rate: 22_050))
            sink.finish()
        }
    }

    func stop() { stopped = true }
}

@MainActor
final class RecordedOutput: AudioOutput {
    var samples: [Float] = []
    var rate = 0.0
    var drained = false
    var stopped = false

    func enqueue(_ block: VoiceBlock, played: Played?) throws {
        samples += block.samples
        rate = block.rate
        played?()
    }

    func drain() async throws { drained = true }
    func stop() { stopped = true }
}

@MainActor
struct InterpreterTests {
    private let input = AudioInput { $0.finish() }
    private let models = TestModels()
    private let output = RecordedOutput()

    private func interpreter(_ results: [Transcript]) -> Interpreter {
        Interpreter(recognizer: Script(results: results), translator: models, voice: models, output: output)
    }

    @Test func onlyFinalSpeechInOrder() async throws {
        let relay = interpreter([
            Transcript(text: "hell", endFrame: 100, isFinal: false),
            Transcript(text: "held", endFrame: 100, isFinal: false),
            Transcript(text: " hello ", endFrame: 100, isFinal: true),
            Transcript(text: "hello", endFrame: 100, isFinal: true),
            Transcript(text: "old", endFrame: 85, isFinal: true),
            Transcript(text: "  ", endFrame: 110, isFinal: true),
            Transcript(text: "world", endFrame: 200, isFinal: true),
            Transcript(text: "world", endFrame: 300, isFinal: true)
        ])
        var events = [RelayEvent]()
        try await relay.run(input) { events.append($0) }
        #expect(events.contains(.preview("hell")))
        #expect(events.contains(.translation("hello", "HELLO")))
        #expect(models.requests == ["hello", "world", "world"])
        #expect(models.spoken == ["HELLO", "WORLD", "WORLD"])
        #expect(output.samples == [1, 2, 3])
        #expect(output.drained)
    }

    @Test func noFinalDoesNotSpeak() async {
        let relay = interpreter([Transcript(text: "preview", endFrame: 10, isFinal: false)])
        await #expect(throws: RelayError.noSpeech) { try await relay.run(input) { _ in } }
        #expect(models.requests.isEmpty)
        #expect(output.samples.isEmpty)
    }

    @Test func noFallbackToOriginalOnEmptyTranslation() async {
        models.translation = " "
        let relay = interpreter([Transcript(text: "original", endFrame: 1, isFinal: true)])
        await #expect(throws: RelayError.self) { try await relay.run(input) { _ in } }
        #expect(models.spoken.isEmpty)
        #expect(output.samples.isEmpty)
    }

    @Test func cancelledTranslationCannotPlayLater() async {
        let relay = interpreter([Transcript(text: "original", endFrame: 10, isFinal: true)])
        let (signal, started) = AsyncStream.makeStream(of: Void.self)
        let (pause, resume) = AsyncStream.makeStream(of: Void.self)
        models.onTranslate = {
            started.yield()
            for await _ in pause { break }
        }
        let task = Task { try await relay.run(input) { _ in } }
        for await _ in signal { break }
        task.cancel()
        relay.stop()
        resume.finish()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(models.stopped && output.stopped)
        #expect(models.spoken.isEmpty)
        #expect(output.samples.isEmpty)
    }
}

struct PauseTests {
    @Test func detectsOneBoundaryAfterSpeech() {
        var detector = PauseDetector()
        let quiet = [Int16](repeating: 45, count: blockSize)
        let speech = [Int16](repeating: -2_500, count: blockSize)
        let noise = Array(repeating: quiet, count: 20) + [speech] + Array(repeating: quiet, count: 12)
        let blocks = noise + Array(repeating: speech, count: 10) + Array(repeating: quiet, count: 36)
        let boundaries = blocks.indices.filter { detector.observe(blocks[$0]) }
        #expect(boundaries == [noise.count + 10 + 9])
    }

    @Test func aSteadyBackgroundDoesNotHidePauses() {
        var detector = PauseDetector()
        let noise = [Int16](repeating: 310, count: blockSize)
        let speech = [Int16](repeating: 3_200, count: blockSize)
        let phrase = Array(repeating: speech, count: 28) + Array(repeating: noise, count: 18)
        let blocks = Array(repeating: noise, count: 40) + phrase + phrase
        let boundaries = blocks.indices.filter { detector.observe(blocks[$0]) }
        #expect(boundaries == [77, 123])
    }
}
