import AVFoundation
import Speech
@preconcurrency import CosyVoiceTTS

struct CosyReference: Sendable {
    let audio: Data
    let rate: Double
    let transcript: String?

    static func recording(_ url: URL) throws -> Self {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let seconds = Double(file.length) / format.sampleRate
        guard (3...30).contains(seconds), format.channelCount <= 2, format.sampleRate <= 192_000,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192),
              let channels = buffer.floatChannelData else { throw RelayError.audioFormat }
        var samples = [Float]()
        samples.reserveCapacity(Int(file.length))
        // AVAudioFile can return a partial buffer even for uncompressed WAV.
        while samples.count < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0 else { throw RelayError.audioFormat }
            for i in 0..<Int(buffer.frameLength) {
                samples.append(format.channelCount == 1 ? channels[0][i] : (channels[0][i] + channels[1][i]) / 2)
            }
        }
        guard samples.allSatisfy(\.isFinite), samples.contains(where: { abs($0) > 0.002 }) else {
            throw RelayError.noSpeech
        }
        return Self(audio: samples.withUnsafeBytes { Data($0) }, rate: format.sampleRate, transcript: nil)
    }
}

@MainActor
final class CosyVoice: OutputVoice {
    static let personal = "cosyvoice3/personal"
    static func preset(_ speaker: PhononSpeaker) -> String { "cosyvoice3/" + speaker.rawValue }

    private static let clearEnglish = "Speak clearly in English."

    static func instruction(id: String, source: Language, target: Language) -> String {
        id == personal && source == .korean && target == .english
            ? clearEnglish : "You are a helpful assistant."
    }

    // Keep short fragments with the following sentence, as in the model's long-form path.
    static func sentences(_ text: String) -> [String] {
        var parts = [String]()
        var pending = ""
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .bySentences) { sentence, _, _, _ in
            guard let sentence else { return }
            if !pending.isEmpty { pending += " " }
            pending += sentence.trimmingCharacters(in: .whitespacesAndNewlines)
            if pending.split(whereSeparator: { $0.isWhitespace }).count >= 6 {
                parts.append(pending)
                pending = ""
            }
        }
        if !pending.isEmpty { parts.append(pending) }
        return parts.count > 1 ? parts : [text]
    }

    nonisolated static func promptStart(tokens: Int, frames: Int, samples: [Float], rate: Int) -> Int {
        // Keep the entire prompt for quiet endings or unexpected token/mel alignment.
        let start = tokens - 75
        guard start > 0, abs(frames - tokens * 2) <= 2 else { return 0 }
        let tail = samples.suffix(3 * rate)
        let energy = tail.reduce(Float.zero) { $0 + $1 * $1 }
        return energy > Float(tail.count) * 0.00001 ? start : 0
    }

    private var shortPrompt: Bool { instruction == Self.clearEnglish }
    private let instruction: String
    let identity: (name: String, id: String)
    private let pack: CosyPack
    private var presetVoice: PhononVoice?
    private let recording: URL?
    private let engine = NativeCosyEngine()
    private let language: String
    private let source: Language
    private var task: Task<Void, Never>?

    init(pack: CosyPack, id: String, phonon: URL?, recording: URL?, source: Language, target: Language) throws {
        guard pack.ready else { throw RelayError.cosy }
        self.source = source
        self.pack = pack
        language = String(describing: target)
        instruction = Self.instruction(id: id, source: source, target: target)
        if id == Self.personal, let recording {
            self.recording = recording
            presetVoice = nil
            identity = ("CosyVoice 3", id)
        } else if let speaker = PhononSpeaker.allCases.first(where: { Self.preset($0) == id }), let phonon {
            self.recording = nil
            presetVoice = PhononVoice(pack: phonon, speaker: speaker)
            identity = ("CosyVoice 3 \(speaker.label)", id)
        } else { throw RelayError.cosy }
    }

    // A matching transcript keeps the model from treating prompt audio as part of the output.
    // Only use assets already installed for the selected input language.
    private static func transcribe(_ url: URL, language: Language) async throws -> String? {
        let module = try await AppleSpeechModule.make(language, model: .speech)
        guard await module.installed, case .speech(let recognizer, _) = module else { return nil }
        let analyzer = SpeechAnalyzer(modules: [recognizer])
        let results = Task {
            var parts = [String]()
            for try await item in recognizer.results where item.isFinal {
                parts.append(String(item.text.characters))
            }
            return parts.joined(separator: " ")
        }
        defer { results.cancel() }
        let file = try AVAudioFile(forReading: url)
        guard let end = try await analyzer.analyzeSequence(from: file) else {
            await analyzer.cancelAndFinishNow()
            return nil
        }
        try await analyzer.finalizeAndFinish(through: end)
        return try await results.value
    }

    private func reference() async throws -> CosyReference {
        if let recording {
            let clip = try await Task.detached { try CosyReference.recording(recording) }.value
            guard let transcript = try? await Self.transcribe(recording, language: source),
                  !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw RelayError("참조 녹음을 받아쓰지 못했습니다. 입력 언어와 녹음 언어가 일치하는지, Apple Speech 언어 팩이 설치됐는지 확인하세요.")
            }
            return CosyReference(audio: clip.audio, rate: clip.rate, transcript: transcript)
        }
        guard let presetVoice else { throw RelayError.cosy }
        defer { self.presetVoice = nil }
        let prompt = "Welcome to our meeting. Let's take a few minutes to review our plans for today."
        var audio = Data()
        for try await block in presetVoice.synthesize(prompt) {
            block.samples.withUnsafeBytes { audio.append(contentsOf: $0) }
        }
        return CosyReference(audio: audio, rate: 24_000, transcript: prompt)
    }

    func synthesize(_ text: String) -> AsyncThrowingStream<VoiceBlock, Error> {
        let (stream, sink) = AsyncThrowingStream.makeStream(of: VoiceBlock.self)
        let work = Task {
            do {
                if await !engine.prepared {
                    try await engine.prepare(pack, reference: reference(), shortPrompt: shortPrompt)
                }
                let parts = shortPrompt ? Self.sentences(text) : [text]
                for (index, part) in parts.enumerated() {
                    try Task.checkCancellation()
                    try await engine.render(part, language: language, instruction: instruction,
                                            streamEnglish: shortPrompt, sink: sink)
                    if index + 1 < parts.count {
                        // Match the model's 200 ms inter-sentence gap.
                        sink.yield(VoiceBlock(samples: Array(repeating: 0, count: 4800), rate: 24_000))
                    }
                }
                sink.finish()
            } catch {
                sink.finish(throwing: Task.isCancelled ? CancellationError() : (error as? RelayError ?? .cosy))
            }
        }
        task = work
        sink.onTermination = { _ in work.cancel() }
        return stream
    }

    func stop() {
        task?.cancel()
        presetVoice?.stop()
    }
}

// Keep the MLX model and reference profile off the main actor and local to this session.
private actor NativeCosyEngine {
    private var voice: (CosyVoiceTTSModel, CosyVoiceVoiceProfile)?
    var prepared: Bool { voice != nil }

    func prepare(_ pack: CosyPack, reference: CosyReference, shortPrompt: Bool) async throws {
        try pack.verify()
        let model = try await CosyVoiceTTSModel.fromPretrained(
            modelId: "aufklarer/CosyVoice3-0.5B-MLX-8bit-full", cacheDir: pack.root, offlineMode: true)
        try Task.checkCancellation()
        let tokenizer = try SpeechTokenizerModel.fromSafetensors(
            at: pack.root.appending(path: "speech_tokenizer.safetensors"))
        try Task.checkCancellation()
        let speaker = try await CamPlusPlusSpeaker.fromPretrained(cacheDir: pack.root, offlineMode: true)
        try Task.checkCancellation()
        let samples = reference.audio.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let profile = try model.extractVoiceProfile(audio: samples, sampleRate: Int(reference.rate),
            speechTokenizer: tokenizer, camppSpeaker: speaker, referenceTranscript: reference.transcript)
        // In instruction mode only the flow model consumes the acoustic prompt.
        // Preserve the full speaker embedding and the original token/mel end alignment.
        if shortPrompt, let tokens = profile.promptToken, let mel = profile.promptFeat {
            let start = CosyVoice.promptStart(tokens: tokens.dim(1), frames: mel.dim(2),
                                              samples: samples, rate: Int(reference.rate))
            voice = (model, CosyVoiceVoiceProfile(speakerEmbedding: profile.speakerEmbedding,
                promptToken: tokens[0..., start...], promptFeat: mel[0..., 0..., (start * 2)...],
                promptText: profile.promptText))
        } else {
            voice = (model, profile)
        }
    }

    func render(_ text: String, language: String, instruction: String, streamEnglish: Bool,
                sink: AsyncThrowingStream<VoiceBlock, Error>.Continuation) throws {
        try Task.checkCancellation()
        guard let (model, profile) = voice else { throw RelayError.cosy }
        func emit(_ samples: [Float], chunkTime: Duration? = nil) throws {
            guard !samples.isEmpty, samples.allSatisfy(\.isFinite) else { throw RelayError.cosy }
            for start in stride(from: 0, to: samples.count, by: 1920) {
                try Task.checkCancellation()
                let end = min(start + 1920, samples.count)
                let block = VoiceBlock(cloneChunkTime: chunkTime, samples: Array(samples[start..<end]), rate: 24_000)
                if case .terminated = sink.yield(block) { throw CancellationError() }
            }
        }
        #if COSY_STREAM
        // Keep the model's long-form segmentation for oversized sentences.
        if streamEnglish, text.split(whereSeparator: { $0.isWhitespace }).count <= 25 {
            var previous = ContinuousClock.now
            try model.streamEnglishClone(text, profile: profile, instruction: instruction) { chunk in
                let now = ContinuousClock.now
                try emit(chunk, chunkTime: previous.duration(to: now))
                previous = now
            }
            return
        }
        #endif
        try emit(model.synthesize(text: text, voiceProfile: profile, language: language, instruction: instruction))
    }
}
