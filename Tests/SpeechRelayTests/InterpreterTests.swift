import Foundation
import Testing
@testable import SpeechRelay

@MainActor
private struct Script: Recognizing {
    let results: [Transcript]
    var language: Language = .english
    var beforeReturn: (() async -> Void)?

    func recognize(_ input: AudioInput, report: @escaping @MainActor (Transcript) -> Void) async throws {
        for result in results { report(result) }
        await beforeReturn?()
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

    private func interpreter(_ results: [Transcript], language: Language = .english) -> Interpreter {
        Interpreter(recognizer: Script(results: results, language: language), translator: models, voice: models, output: output)
    }

    @Test func koreanFinalFragmentsBelongToOneUtterance() async throws {
        let relay = interpreter([
            Transcript(text: "아 근데", endFrame: 6400, isFinal: true),
            Transcript(text: "이 영상", startFrame: 7000, endFrame: 12000, isFinal: false),
            Transcript(text: "이 기능은", startFrame: 7000, endFrame: 16000, isFinal: true),
            Transcript(text: "이 기능은", startFrame: 7000, endFrame: 16000, isFinal: true),
            Transcript(text: "유용", startFrame: 16700, endFrame: 22000, isFinal: true),
            Transcript(text: "합니다.", startFrame: 22000, endFrame: 30000, isFinal: true)
        ], language: .korean)
        var events = [RelayEvent]()
        try await relay.run(input) { events.append($0) }
        #expect(events.contains(.preview("아 근데 이 영상")))
        #expect(models.requests == ["아 근데 이 기능은 유용합니다."])
        #expect(models.spoken == models.requests)
    }

    @Test func preservesShortReplyAndFlushesOnlyFinalTextAtEnd() async throws {
        let relay = interpreter([
            Transcript(text: "네", startFrame: 31000, endFrame: 34000, isFinal: true),
            Transcript(text: "다음 안건", startFrame: 35000, endFrame: 50000, isFinal: true),
            Transcript(text: "임시", startFrame: 50000, endFrame: 51000, isFinal: false)
        ], language: .korean)
        try await relay.run(input) { _ in }
        #expect(models.requests == ["네", "다음 안건"])
        #expect(models.spoken == models.requests)
    }

    @Test func punctuationAloneNeverBecomesASeparateTranslation() async throws {
        let relay = interpreter([
            Transcript(text: "질문하실", endFrame: 8000, isFinal: true),
            Transcript(text: "분", startFrame: 8000, endFrame: 12000, isFinal: true),
            Transcript(text: "계신가요?", startFrame: 12000, endFrame: 26000, isFinal: true),
            Transcript(text: ".", startFrame: 26000, endFrame: 38000, isFinal: true)
        ], language: .korean)
        try await relay.run(input) { _ in }
        #expect(models.requests == ["질문하실 분 계신가요?"])
        #expect(models.spoken == models.requests)
    }

    @Test func koreanBoundariesPreserveAudioRangesAndDoNotMergeAcrossPauses() {
        var lines = [Transcript]()
        let buffer = Utterances(language: .korean, preview: { _ in }) { lines.append($0) }
        buffer.receive(Transcript(text: "회의에", startFrame: 100, endFrame: 6400, isFinal: true))
        buffer.receive(Transcript(text: "참석하실 분", startFrame: 7200, endFrame: 25000, isFinal: true))
        #expect(lines.isEmpty)
        buffer.receive(Transcript(text: "계신가요?", startFrame: 42000, endFrame: 56000, isFinal: true))
        #expect(lines.map(\.text) == ["회의에 참석하실 분", "계신가요?"])
        #expect(lines.map(\.startFrame) == [100, 42000])
        #expect(lines.map(\.endFrame) == [25000, 56000])
        #expect(lines.allSatisfy { $0.isFinal })
    }

    @Test func unpunctuatedKoreanHasBoundedWaitAndCancellationDropsPendingSpeech() async throws {
        var lines = [String]()
        var preview = ""
        let buffer = Utterances(language: .korean, preview: { preview = $0 }) { lines.append($0.text) }
        let stopped = Utterances(language: .korean, preview: { _ in }) { lines.append($0.text) }
        let part = Transcript(text: "첫 번째 안건", endFrame: 8000, isFinal: true)
        stopped.receive(part)
        stopped.cancel()
        buffer.receive(part)
        buffer.receive(Transcript(text: "아직", startFrame: 8400, endFrame: 12000, isFinal: false))
        #expect(lines.isEmpty)
        for _ in 0..<40 where lines.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(lines == ["첫 번째 안건"])
        #expect(preview == "아직")
        buffer.flush()
        #expect(lines.count == 1)
    }

    @Test func durationAloneDoesNotSeparateAKoreanPredicateAndClearEndingsDoNotWait() {
        var lines = [String]()
        let buffer = Utterances(language: .korean, preview: { _ in }) { lines.append($0.text) }
        buffer.receive(Transcript(text: "네", endFrame: 1000, isFinal: true))
        buffer.receive(Transcript(text: "좋습니다", startFrame: 1000, endFrame: 8000, isFinal: true))
        #expect(lines == ["네", "좋습니다"])
        buffer.receive(Transcript(text: "앞서 논의한", startFrame: 8000, endFrame: 44000, isFinal: true))
        buffer.receive(Transcript(text: "안건에 대해", startFrame: 44000, endFrame: 104000, isFinal: true))
        #expect(lines == ["네", "좋습니다"])
        buffer.receive(Transcript(text: "말씀드리겠습니다.", startFrame: 104000, endFrame: 140000, isFinal: true))
        #expect(lines.last == "앞서 논의한 안건에 대해 말씀드리겠습니다.")
    }

    @Test func verifiedKoreanClauseFlushesImmediatelyAndOnlyOnce() {
        var lines = [Transcript]()
        let buffer = Utterances(language: .korean, preview: { _ in }) { lines.append($0) }
        buffer.receive(Transcript(text: "오늘은", endFrame: 6000, isFinal: true))
        let clause = Transcript(text: "예산을 검토하고", startFrame: 6000, endFrame: 44000,
                                isFinal: true, endsClause: true)
        buffer.receive(clause)
        buffer.receive(clause)
        #expect(lines.map(\.text) == ["오늘은 예산을 검토하고"])
        buffer.receive(Transcript(text: "다음 단계는", startFrame: 44000, endFrame: 60000, isFinal: false))
        buffer.receive(Transcript(text: "계획을 정하겠습니다.", startFrame: 44000, endFrame: 90000, isFinal: true))
        #expect(lines.map(\.text) == ["오늘은 예산을 검토하고", "계획을 정하겠습니다."])
        #expect(lines.map(\.startFrame) == [0, 44000])
        #expect(lines.map(\.endFrame) == [44000, 90000])
    }

    @Test func aPeriodAfterAModifierDoesNotSeparateItFromTheNextWords() {
        var lines = [String]()
        let buffer = Utterances(language: .korean, preview: { _ in }) { lines.append($0.text) }
        buffer.receive(Transcript(text: "오늘 참석하신.", endFrame: 30000, isFinal: true))
        #expect(lines.isEmpty)
        buffer.receive(Transcript(text: "분들의 의견을 모으겠습니다.", startFrame: 30000, endFrame: 72000, isFinal: true))
        #expect(lines == ["오늘 참석하신 분들의 의견을 모으겠습니다."])
    }

    @Test func aPeriodAfterAnObjectOrReportedSpeechStillNeedsThePredicate() {
        var lines = [String]()
        let buffer = Utterances(language: .korean, preview: { _ in }) { lines.append($0.text) }
        buffer.receive(Transcript(text: "새로 준비한 자료를.", endFrame: 32000, isFinal: true))
        buffer.receive(Transcript(text: "전달하겠다고.", startFrame: 32000, endFrame: 50000, isFinal: true))
        #expect(lines.isEmpty)
        buffer.receive(Transcript(text: "말한 적은 없습니다.", startFrame: 50000, endFrame: 82000, isFinal: true))
        #expect(lines == ["새로 준비한 자료를 전달하겠다고 말한 적은 없습니다."])
    }

    @Test func aContinuingDraftKeepsTheFinalFragmentWithItsPredicate() async throws {
        var lines = [String]()
        let buffer = Utterances(language: .korean, preview: { _ in }) { lines.append($0.text) }
        buffer.receive(Transcript(text: "회의에 참석하신", endFrame: 32000, isFinal: true))
        var text = ""
        var end: Int64 = 32000
        for word in ["분들의", " 의견을", " 정리해서", " 내일까지", " 보내"] {
            try await Task.sleep(for: .milliseconds(650))
            text += word
            end += 10400
            buffer.receive(Transcript(text: text, startFrame: 32000, endFrame: end, isFinal: false))
        }
        #expect(lines.isEmpty)
        buffer.receive(Transcript(text: text + "겠습니다.", startFrame: 32000, endFrame: end + 6000, isFinal: true))
        #expect(lines == ["회의에 참석하신 분들의 의견을 정리해서 내일까지 보내겠습니다."])
    }

    @Test func stoppingBeforeRecognizerShutdownCancelsThePendingConfirmation() async throws {
        let (ready, started) = AsyncStream.makeStream(of: Void.self)
        let (pause, resume) = AsyncStream.makeStream(of: Void.self)
        let shutdown = Task { for await _ in pause { break } }
        defer { resume.finish() }
        let fragment = Transcript(text: "질문하실 분", endFrame: 12000, isFinal: true)
        let script = Script(results: [fragment], language: .korean) {
            started.yield()
            await shutdown.value
        }
        let relay = Interpreter(recognizer: script, translator: models, voice: models, output: output)
        var events = [RelayEvent]()
        let task = Task { try await relay.run(input) { events.append($0) } }
        for await _ in ready { break }
        task.cancel()
        relay.stop()
        await #expect(throws: CancellationError.self) { try await task.value }
        try await Task.sleep(for: .milliseconds(1400))
        #expect(events == [.preview("질문하실 분")])
        #expect(models.requests.isEmpty)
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
    @Test func longKoreanSpeechDoesNotCutAtABreathOrInTheMiddleOfAWord() {
        var detector = PauseDetector(language: .korean)
        let quiet = [Int16](repeating: 0, count: blockSize)
        let speech = [Int16](repeating: 2_500, count: blockSize)
        let first = Array(repeating: speech, count: 100) + Array(repeating: quiet, count: 6)
        let next = Array(repeating: speech, count: 60) + Array(repeating: quiet, count: 5)
        let blocks = first + next + Array(repeating: speech, count: 210) + Array(repeating: quiet, count: 25)
        let boundaries = blocks.indices.filter { detector.observe(blocks[$0]) }
        #expect(boundaries == [blocks.count - 1])
    }

    @Test func idleTimeDoesNotShortenTheNextPhrase() {
        var detector = PauseDetector(language: .korean)
        let quiet = [Int16](repeating: 0, count: blockSize)
        let speech = [Int16](repeating: 2_500, count: blockSize)
        let first = Array(repeating: quiet, count: 250) + Array(repeating: speech, count: 175)
        let next = Array(repeating: speech, count: 50) + Array(repeating: quiet, count: 25)
        let before = first.indices.filter { detector.observe(first[$0]) }
        let after = next.indices.filter { detector.observe(next[$0]) }
        #expect(before.isEmpty)
        #expect(after == [next.count - 1])
    }

    @Test func aKoreanEndingOnlyShortensTheWaitForTheSpeechItCovers() {
        var detector = PauseDetector(language: .korean)
        let quiet = [Int16](repeating: 0, count: blockSize)
        let speech = [Int16](repeating: 2_500, count: blockSize)
        let phrase = Array(repeating: speech, count: 10)
        let blocks = phrase + Array(repeating: quiet, count: 15) + phrase + Array(repeating: quiet, count: 30)
        let end = Int64(phrase.count * blockSize)
        let boundaries = blocks.indices.filter { detector.observe(blocks[$0], endingFrame: end) }
        #expect(boundaries == [19, 59])
        #expect(Utterances.hasKoreanEnding("맞습니다. "))
        #expect(Utterances.hasKoreanEnding("질문하실 분 계신가요?"))
        #expect(!Utterances.hasKoreanEnding("질문하실."))
    }

    @Test func koreanWaitsThroughABreathBeforeThePredicate() {
        var detector = PauseDetector(language: .korean)
        let quiet = [Int16](repeating: 0, count: blockSize)
        let speech = [Int16](repeating: 2_500, count: blockSize)
        let phrase = Array(repeating: speech, count: 10)
        let blocks = phrase + Array(repeating: quiet, count: 22) + phrase + Array(repeating: quiet, count: 30)
        let boundaries = blocks.indices.filter { detector.observe(blocks[$0]) }
        #expect(boundaries == [66])
    }

    @Test func detectsOneBoundaryAfterSpeech() {
        var detector = PauseDetector(language: .english)
        let quiet = [Int16](repeating: 45, count: blockSize)
        let speech = [Int16](repeating: -2_500, count: blockSize)
        let noise = Array(repeating: quiet, count: 20) + [speech] + Array(repeating: quiet, count: 12)
        let blocks = noise + Array(repeating: speech, count: 10) + Array(repeating: quiet, count: 36)
        let boundaries = blocks.indices.filter { detector.observe(blocks[$0]) }
        #expect(boundaries == [noise.count + 10 + 9])
    }

    @Test func aSteadyBackgroundDoesNotHidePauses() {
        var detector = PauseDetector(language: .english)
        let noise = [Int16](repeating: 310, count: blockSize)
        let speech = [Int16](repeating: 3_200, count: blockSize)
        let phrase = Array(repeating: speech, count: 28) + Array(repeating: noise, count: 18)
        let blocks = Array(repeating: noise, count: 40) + phrase + phrase
        let boundaries = blocks.indices.filter { detector.observe(blocks[$0]) }
        #expect(boundaries == [77, 123])
    }
}
