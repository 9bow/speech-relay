import AVFoundation
import Testing
@testable import SpeechRelay

final class MemoryDefaults: UserDefaults {
    private var values = [String: Any]()
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
    override func string(forKey key: String) -> String? { values[key] as? String }
}

@MainActor
struct RecordingTests {
    @Test func onlyVoiceSelectionPersistsAcrossLaunches() {
        let store = MemoryDefaults()
        let model = SessionModel(defaults: store)
        #expect(model.recordingFolder == nil)
        model.applySettings(voiceID: "english-1", recordingFolder: URL(filePath: "/tmp"))
        #expect(model.recordingFolder != nil)
        model.target = .japanese
        #expect(model.voiceID.isEmpty)
        model.applySettings(voiceID: "japanese-1", recordingFolder: nil)
        let reopened = SessionModel(defaults: store)
        #expect(reopened.recordingFolder == nil)
        #expect(reopened.voiceID == "english-1")
        reopened.target = .japanese
        #expect(reopened.voiceID == "japanese-1")
        reopened.applySettings(voiceID: "", recordingFolder: nil)
        #expect(reopened.voiceID.isEmpty)
    }

    private func session() throws -> SessionRecording {
        try SessionRecording(parent: URL(filePath: "/tmp"), source: .korean, target: .english,
                             voice: ("Test Voice", "voice-id"), example: false)
    }

    @Test func splitOriginalAndPlayedSamplesByUtterance() async throws {
        let recording = try session()
        defer { try? FileManager.default.removeItem(at: recording.folder) }
        recording.appendInput([5, 7, 9, 11, 13, 15, 17])
        let first = recording.begin(Transcript(text: "<test>&", startFrame: 1, endFrame: 4, isFinal: true))
        first.translation = "A & B"
        first.latency = 39
        let one = first.receipt(for: VoiceBlock(samples: [0.1, 0.2], rate: 22_050))
        let two = first.receipt(for: VoiceBlock(samples: [-0.5, 0.6], rate: 22_050))
        first.synthesisEnded()
        recording.appendInput([19, 21, 23, 25])
        let next = recording.begin(Transcript(text: "<test>&", startFrame: 6, endFrame: 10, isFinal: true))
        next.translation = "A & B"
        let audible = next.receipt(for: VoiceBlock(samples: [0.7], rate: 16_000))
        let discarded = next.receipt(for: VoiceBlock(samples: [0.8], rate: 16_000))
        next.synthesisEnded()
        two()
        one()
        audible()
        let url = try await recording.finish().value
        discarded()
        let index = try #require(url)
        let html = try String(contentsOf: index, encoding: .utf8)
        #expect(html.contains("&lt;test&gt;&amp;"))
        #expect(html.contains("A &amp; B"))
        #expect(!html.contains("<test>"))
        #expect(html.contains("미완료"))
        let entry = try loadRecord(1, in: recording.folder)
        #expect(entry.confirmationToQueueMS == 39)
        #expect(entry.complete)
        #expect(entry.voiceID == "voice-id")
        #expect(entry.outputSampleRate == 22_050)
        let second = try loadRecord(2, in: recording.folder)
        #expect(!second.complete)
        #expect(second.startFrame == 6)
        #expect(second.endFrame == 10)
        #expect(second.outputSampleRate == 16_000)
        let source1 = try samples("0001-input.wav", in: recording.folder)
        let source2 = try samples("0002-input.wav", in: recording.folder)
        let rendered1 = try samples("0001-output.wav", in: recording.folder)
        let rendered2 = try samples("0002-output.wav", in: recording.folder)
        #expect(source1.map { Int(($0 * 32768).rounded()) } == [7, 9, 11])
        #expect(source2.map { Int(($0 * 32768).rounded()) } == [17, 19, 21, 23])
        #expect(rendered1 == [0.1, 0.2, -0.5, 0.6])
        #expect(rendered2 == [0.7])
    }

    @Test func noOutputFileForUnplayedVoice() async throws {
        let recording = try session()
        defer { try? FileManager.default.removeItem(at: recording.folder) }
        recording.appendInput([100, 101, 102, 103])
        let clip = recording.begin(Transcript(text: "Speech", startFrame: 0, endFrame: 4, isFinal: true))
        _ = clip.receipt(for: VoiceBlock(samples: [0.4], rate: 16_000))
        _ = try await recording.finish().value
        let entry = try loadRecord(1, in: recording.folder)
        #expect(!entry.complete)
        #expect(entry.outputFile == nil)
        #expect(entry.inputFile != nil)
        #expect(!FileManager.default.fileExists(atPath: recording.folder.appending(path: "0001-output.wav").path))
    }

    @Test func stoppingDuringDictationRetainsDraftAndInputOnly() async throws {
        let recording = try session()
        defer { try? FileManager.default.removeItem(at: recording.folder) }
        recording.appendInput([5, 6, 7, 8])
        let url = try await recording.finish(draft: "아직").value
        let index = try #require(url)
        let html = try String(contentsOf: index, encoding: .utf8)
        let entry = try loadRecord(1, in: recording.folder)
        #expect(!entry.transcriptFinal)
        #expect(entry.original == "아직")
        #expect(entry.inputFile != nil)
        #expect(entry.translation == nil)
        #expect(entry.outputFile == nil)
        #expect(html.contains("미확정"))
    }

    @Test func longSilencePreservesFramePositions() async throws {
        let recording = try session()
        defer { try? FileManager.default.removeItem(at: recording.folder) }
        let count = 125 * inputRate
        recording.appendInput([Int16](repeating: 0, count: count))
        recording.appendInput([40, 90, 30])
        _ = recording.begin(Transcript(text: "one", startFrame: Int64(count),
                                       endFrame: Int64(count + 3), isFinal: true))
        _ = try await recording.finish().value
        let input = try samples("0001-input.wav", in: recording.folder)
        #expect(input.map { Int(($0 * 32768).rounded()) } == [40, 90, 30])
    }
}

func loadRecord(_ number: Int, in folder: URL) throws -> SegmentRecord {
    let file = folder.appending(path: String(format: "%04d.json", number))
    return try JSONDecoder().decode(SegmentRecord.self, from: Data(contentsOf: file))
}

func samples(_ name: String, in folder: URL) throws -> [Float] {
    let file = try AVAudioFile(forReading: folder.appending(path: name))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096))
    var data = [Float]()
    // A short AVAudioFile read need not mean EOF.
    while file.framePosition < file.length {
        try file.read(into: buffer)
        try #require(buffer.frameLength > 0)
        let channel = try #require(buffer.floatChannelData?[0])
        data += UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
    }
    return data
}
