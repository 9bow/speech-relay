import AVFoundation

struct SegmentRecord: Codable, Sendable {
    let number: Int
    let source: String
    let target: String
    let example: Bool
    let voice: String
    let voiceID: String
    let startFrame: Int64
    let endFrame: Int64
    let inputSampleRate: Int
    var outputSampleRate: Double
    let original: String
    let transcriptFinal: Bool
    var translation: String?
    var confirmationToQueueMS: Int?
    var complete = false
    var inputFile: String?
    var outputFile: String?

    var stem: String { String(format: "%04d", number) }
}

@MainActor
final class SessionRecording {
    let folder: URL
    private let source: Language
    private let target: Language
    private let example: Bool
    private let voice: (name: String, id: String)
    private var clips: [ReviewClip] = []
    private var input = [Int16]()
    private var base: Int64 = 0

    init(parent: URL, source: Language, target: Language, voice: (name: String, id: String), example: Bool) throws {
        self.source = source
        self.target = target
        self.voice = voice
        self.example = example
        let date = Date().ISO8601Format().replacingOccurrences(of: ":", with: "-")
        folder = parent.appending(path: "Speech Relay \(date) \(UUID().uuidString.prefix(6))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    func appendInput(_ samples: [Int16]) {
        input += samples
        // Bound the unconfirmed window during prolonged silence.
        if input.count > inputRate * 120 { discard(inputRate * 30) }
    }

    private func discard(_ count: Int) {
        base += Int64(count)
        input.removeFirst(count)
    }

    func begin(_ transcript: Transcript) -> ReviewClip {
        let start = min(input.count, max(0, Int(transcript.startFrame - base)))
        let end = min(input.count, max(start, Int(transcript.endFrame - base)))
        let record = SegmentRecord(
            number: clips.count + 1, source: source.rawValue, target: target.rawValue, example: example,
            voice: voice.name, voiceID: voice.id, startFrame: base + Int64(start),
            endFrame: base + Int64(end), inputSampleRate: inputRate, outputSampleRate: 0,
            original: transcript.text.trimmingCharacters(in: .whitespacesAndNewlines),
            transcriptFinal: transcript.isFinal
        )
        let clip = ReviewClip(folder: folder, record: record, original: Array(input[start..<end]))
        clips.append(clip)
        discard(end)
        return clip
    }

    func finish(draft: String = "") -> Task<URL?, Error> {
        // Preserve an interrupted utterance without speaking it. Ignore a quiet trailing buffer.
        if !input.isEmpty && (!draft.isEmpty || input.contains(where: { abs(Int($0)) >= 1_024 })) {
            _ = begin(Transcript(text: draft, startFrame: base, endFrame: base + Int64(input.count), isFinal: false))
        }
        input = []
        let writes = clips.map { $0.save() }
        return Task.detached(priority: .utility) { [folder] in
            guard !writes.isEmpty else { return nil }
            var records = [SegmentRecord]()
            for write in writes { records.append(try await write.value) }
            return try await ReviewPage.write(records, in: folder)
        }
    }
}

@MainActor
final class ReviewClip {
    private let folder: URL
    private var record: SegmentRecord
    private var original: [Int16]
    private var scheduled = 0
    private var played: [Int: [Float]] = [:]
    private var synthesisComplete = false
    private var write: Task<SegmentRecord, Error>?

    var translation: String? {
        get { record.translation }
        set { record.translation = newValue }
    }
    var latency: Int? {
        get { record.confirmationToQueueMS }
        set { record.confirmationToQueueMS = newValue }
    }

    init(folder: URL, record: SegmentRecord, original: [Int16]) {
        self.folder = folder
        self.record = record
        self.original = original
    }

    func receipt(for block: VoiceBlock) -> Played {
        let position = scheduled
        scheduled += 1
        record.outputSampleRate = block.rate
        return { [weak self] in
            guard let self, self.write == nil else { return }
            self.played[position] = block.samples
            self.saveIfComplete()
        }
    }

    func synthesisEnded() {
        synthesisComplete = true
        saveIfComplete()
    }

    private func saveIfComplete() {
        if synthesisComplete && played.count == scheduled { _ = save() }
    }

    // Flush each completed utterance independently. A stopped clip contains only acknowledged buffers.
    func save() -> Task<SegmentRecord, Error> {
        if let write { return write }
        record.complete = synthesisComplete && played.count == scheduled
        let task = Task.detached(priority: .utility) { [record, original, played, folder] in
            var entry = record
            if !original.isEmpty {
                let name = entry.stem + "-input.wav"
                try Self.wav(original, rate: Double(entry.inputSampleRate), format: .pcmFormatInt16,
                             to: folder.appending(path: name))
                entry.inputFile = name
            }
            if !played.isEmpty {
                let samples = played.sorted { $0.key < $1.key }.flatMap(\.value)
                let name = entry.stem + "-output.wav"
                try Self.wav(samples, rate: entry.outputSampleRate, format: .pcmFormatFloat32,
                             to: folder.appending(path: name))
                entry.outputFile = name
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(entry).write(to: folder.appending(path: entry.stem + ".json"), options: .atomic)
            return entry
        }
        write = task
        original = []
        played = [:]
        return task
    }

    private nonisolated static func wav<T>(_ samples: [T], rate: Double, format: AVAudioCommonFormat,
                                            to url: URL) throws {
        guard let mono = AVAudioFormat(commonFormat: format, sampleRate: rate, channels: 1, interleaved: true),
              let buffer = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(samples.count))
        else { throw RelayError.audioFormat }
        buffer.frameLength = buffer.frameCapacity
        let channel = buffer.mutableAudioBufferList.pointee.mBuffers
        try samples.withUnsafeBytes { bytes in
            guard bytes.count == channel.mDataByteSize, let data = channel.mData, let base = bytes.baseAddress
            else { throw RelayError.audioFormat }
            data.copyMemory(from: base, byteCount: bytes.count)
        }
        let file = try AVAudioFile(forWriting: url, settings: mono.settings, commonFormat: format, interleaved: true)
        defer { file.close() }
        try file.write(from: buffer)
    }
}
