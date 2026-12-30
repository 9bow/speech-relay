import Foundation
import Testing
@testable import SpeechRelay

struct ReferenceRecorderTests {
    @Test func promptMatchesEveryInputLanguage() {
        let prompts = Language.allCases.map(\.recordingPrompt)
        #expect(Set(prompts).count == Language.allCases.count)
        #expect(prompts.allSatisfy { $0.count >= 30 })
    }

    @Test func rejectsShortOrSilentTakesBeforeWriting() {
        let url = URL(filePath: "/tmp").appending(path: UUID().uuidString + ".wav")
        var take = ReferenceTake()
        take.append(Array(repeating: 0, count: inputRate * 3 - 1))
        #expect(throws: RelayError("3초 이상 녹음해 주세요.")) { try take.write(to: url) }
        take.append([0])
        #expect(throws: RelayError.noSpeech) { try take.write(to: url) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func rejectsLowBackgroundNoiseAndIsolatedClicks() {
        var take = ReferenceTake()
        take.append(Array(repeating: 100, count: inputRate * 3))
        take.append([.min, .max] + Array(repeating: 0, count: inputRate / 20))
        #expect(throws: RelayError.noSpeech) { try take.validate() }
    }

    @MainActor
    @Test func recordedWAVPassesTheCloningReader() async throws {
        let url = URL(filePath: "/tmp").appending(path: UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let (input, sink) = AudioInput.makeStream()
        for _ in 0..<75 { sink.yield(Array(repeating: 8192, count: blockSize)) }
        sink.finish()
        let take = try await ReferenceTake.capture(input) { _ in }
        #expect(take.seconds == 3)
        #expect(!take.full)
        try take.write(to: url)
        let reference = try CosyReference.recording(url)
        #expect(reference.rate == Double(inputRate))
        #expect(reference.audio.count == inputRate * 3 * MemoryLayout<Float>.size)
        #expect(reference.audio.withUnsafeBytes { $0.loadUnaligned(as: Float.self) } == 0.25)
    }

    @MainActor
    @Test func stopsAtThirtySecondsWithoutWaitingForMoreInput() async throws {
        let (input, sink) = AudioInput.makeStream()
        sink.yield(Array(repeating: 1024, count: inputRate * 30 - 1))
        sink.yield([.min, 1234])
        sink.finish(throwing: RelayError.overload)
        var progress = [Double]()
        let take = try await ReferenceTake.capture(input) { progress.append($0) }
        #expect(take.full)
        #expect(progress.last == 30)
        #expect(take.samples.last == .min)
    }

    @MainActor
    @Test func interruptionNeverReturnsAPartialRecording() async {
        let (input, sink) = AudioInput.makeStream()
        sink.yield(Array(repeating: 8192, count: inputRate * 4))
        sink.finish(throwing: RelayError.deviceChanged)
        await #expect(throws: RelayError.deviceChanged) {
            try await ReferenceTake.capture(input) { _ in }
        }
    }
}
