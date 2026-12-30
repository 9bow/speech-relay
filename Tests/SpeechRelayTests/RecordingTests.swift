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
    @Test func playbackSpeedFollowsOutputLanguage() {
        let store = MemoryDefaults()
        let model = SessionModel(defaults: store)
        #expect(model.voiceSpeed == 1)
        model.applySettings(voiceID: "", recordingFolder: nil, speed: 1.5)
        model.target = .japanese
        #expect(model.voiceSpeed == 1)
        model.applySettings(voiceID: "", recordingFolder: nil, speed: 0.75)
        let reopened = SessionModel(defaults: store)
        #expect(reopened.voiceSpeed == 1.5)
        reopened.target = .japanese
        #expect(reopened.voiceSpeed == 0.75)
        reopened.applySettings(voiceID: "", recordingFolder: nil, speed: 1)
        #expect(reopened.voiceSpeed == 1)
    }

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
        #expect(html.contains("Apple Speech"))
        #expect(!html.contains("transcript.txt"))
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

    @Test func textOnlyPreservesTimeAndUntranslatedRowsButNeverWritesMedia() async throws {
        let recording = try SessionRecording(parent: URL(filePath: "/tmp"), source: .korean, target: .english,
                                             voice: ("Voice", "voice-id"), example: false,
                                             saveAudio: false, saveText: true)
        defer { try? FileManager.default.removeItem(at: recording.folder) }
        recording.appendInput([32000, -24000])
        let frame = Int64(inputRate * 3723)
        let first = recording.begin(Transcript(text: "안녕하세요.", startFrame: frame, endFrame: frame + 5, isFinal: true))
        first.translation = "Hello,\r\nworld."
        first.receipt(for: VoiceBlock(samples: [0.7], rate: 16_000))()
        first.synthesisEnded()
        _ = recording.begin(Transcript(text: "다음", startFrame: frame + 16000, endFrame: frame + 17000, isFinal: true))
        let url = try await recording.finish(draft: "미확정").value
        let original = try #require(url)
        #expect(original.lastPathComponent == "transcript.txt")
        let translation = recording.folder.appending(path: "translation.txt")
        #expect(try String(contentsOf: original, encoding: .utf8) == "0001 [01:02:03] 안녕하세요.\n0002 [01:02:04] 다음\n")
        #expect(try String(contentsOf: translation, encoding: .utf8) == "0001 [01:02:03] Hello, world.\n0002 [01:02:04] [번역 미완료]\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: recording.folder.path).sorted() ==
                ["transcript.txt", "translation.txt"])
    }

    @Test func textWithoutFinalsLeavesNoFiles() async throws {
        let recording = try SessionRecording(parent: URL(filePath: "/tmp"), source: .english, target: .korean,
                                             voice: ("Voice", "id"), example: false, saveAudio: false, saveText: true)
        defer { try? FileManager.default.removeItem(at: recording.folder) }
        recording.appendInput([3000])
        let url = try await recording.finish(draft: "not ready").value
        #expect(url == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: recording.folder.path).isEmpty)
    }

    @Test func textIncludesRepeatedLinesBeyondDisplayLimit() async throws {
        let recording = try SessionRecording(parent: URL(filePath: "/tmp"), source: .korean, target: .english,
                                             voice: ("Voice", "id"), example: false, saveAudio: false, saveText: true)
        defer { try? FileManager.default.removeItem(at: recording.folder) }
        for i in 0..<65 {
            let start = Int64(i * inputRate)
            let clip = recording.begin(Transcript(text: "확인", startFrame: start, endFrame: start + 1, isFinal: true))
            clip.translation = "Confirmed \(i)"
        }
        _ = try await recording.finish().value
        let url = recording.folder.appending(path: "translation.txt")
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 65)
        #expect(lines.first == "0001 [00:00:00] Confirmed 0")
        #expect(lines.last == "0065 [00:01:04] Confirmed 64")
    }

    @Test func simultaneousExportsKeepReviewAndExcludeDraftFromText() async throws {
        let settings = ModelSettings(recognition: .dictation, translation: .highFidelity, keywords: "hidden-term")
        let recording = try SessionRecording(parent: URL(filePath: "/tmp"), source: .korean, target: .english,
                                             voice: ("Voice", "id"), example: false, models: settings, saveText: true)
        defer { try? FileManager.default.removeItem(at: recording.folder) }
        recording.appendInput([7, 9, 12, 13])
        let first = recording.begin(Transcript(text: "네", startFrame: 0, endFrame: 2, isFinal: true))
        first.translation = "Yes"
        let url = try await recording.finish(draft: "아직").value
        #expect(url?.pathExtension == "html")
        let page = try String(contentsOf: #require(url), encoding: .utf8)
        #expect(page.contains(settings.recognition.title) && page.contains(settings.translation.title))
        #expect(page.contains("transcript.txt") && page.contains("translation.txt"))
        let entry = try loadRecord(1, in: recording.folder)
        #expect(entry.recognitionModel == "dictation" && entry.translationModel == "highFidelity")
        #expect(try loadRecord(2, in: recording.folder).original == "아직")
        let text = try String(contentsOf: recording.folder.appending(path: "transcript.txt"), encoding: .utf8)
        #expect(text == "0001 [00:00:00] 네\n")
        let metadata = try String(contentsOf: recording.folder.appending(path: "0001.json"), encoding: .utf8)
        #expect(!metadata.contains("hidden-term"))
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
