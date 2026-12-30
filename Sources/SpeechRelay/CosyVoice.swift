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

    static func instruction(id: String, source: Language, target: Language) -> String {
        id == personal && source == .korean && target == .english
            ? "Speak clearly in English." : "You are a helpful assistant."
    }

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
                    try await engine.prepare(pack, reference: reference())
                }
                let samples = try await engine.render(text, language: language, instruction: instruction)
                for start in stride(from: 0, to: samples.count, by: 1920) {
                    try Task.checkCancellation()
                    let end = min(start + 1920, samples.count)
                    sink.yield(VoiceBlock(samples: Array(samples[start..<end]), rate: 24_000))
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

    func prepare(_ pack: CosyPack, reference: CosyReference) async throws {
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
        voice = (model, profile)
    }

    func render(_ text: String, language: String, instruction: String) throws -> [Float] {
        try Task.checkCancellation()
        guard let (model, profile) = voice else { throw RelayError.cosy }
        let samples = model.synthesize(text: text, voiceProfile: profile, language: language, instruction: instruction)
        try Task.checkCancellation()
        guard !samples.isEmpty, samples.allSatisfy(\.isFinite) else { throw RelayError.cosy }
        return samples
    }
}
