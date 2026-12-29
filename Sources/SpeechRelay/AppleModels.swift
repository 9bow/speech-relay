import AVFoundation
import Translation

@MainActor
final class AppleTranslator: Translating {
    // TranslationSession is not Sendable. The interpreter has one serial translation consumer.
    private nonisolated(unsafe) let session: TranslationSession

    init(source: Language, target: Language) async throws {
        guard source != target else { throw RelayError("입력과 출력 언어를 다르게 선택해 주세요.") }
        let from = source.locale.language
        let to = target.locale.language
        let availability: LanguageAvailability
        if #available(macOS 26.4, *) {
            availability = LanguageAvailability(preferredStrategy: .lowLatency)
        } else {
            availability = LanguageAvailability()
        }
        switch await availability.status(from: from, to: to) {
        case .installed: break
        case .supported: throw RelayError.translationPack
        default: throw RelayError("이 언어 조합은 Apple 번역에서 지원하지 않습니다.")
        }
        if #available(macOS 26.4, *) {
            session = TranslationSession(installedSource: from, target: to, preferredStrategy: .lowLatency)
        } else {
            session = TranslationSession(installedSource: from, target: to)
        }
        try await session.prepareTranslation()
    }

    func translate(_ text: String) async throws -> String {
        try await session.translate(text).targetText
    }
}

@MainActor
final class AppleVoice: Synthesizing {
    private let synthesizer = AVSpeechSynthesizer()
    let voice: AVSpeechSynthesisVoice

    static func choices(for language: Language) -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language == language.rawValue && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func label(_ voice: AVSpeechSynthesisVoice) -> String {
        switch voice.quality {
        case .enhanced: "\(voice.name) (고품질)"
        case .premium: "\(voice.name) (프리미엄)"
        default: voice.name
        }
    }

    init(_ language: Language, identifier: String = "") throws {
        if identifier.isEmpty {
            guard let selected = AVSpeechSynthesisVoice(language: language.rawValue) else { throw RelayError.noVoice }
            voice = selected
        } else {
            guard let selected = Self.choices(for: language).first(where: { $0.identifier == identifier }) else {
                throw RelayError("저장한 목소리를 사용할 수 없습니다. 설정에서 다른 목소리를 선택해 주세요.")
            }
            voice = selected
        }
    }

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

    func synthesize(_ text: String) -> AsyncThrowingStream<VoiceBlock, Error> {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        let (stream, sink) = AsyncThrowingStream.makeStream(of: VoiceBlock.self)
        // write() hands PCM to this process. speak() would go to the default speaker.
        synthesizer.write(utterance) { @Sendable buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
                sink.finish()
                return
            }
            guard let samples = pcm.floatChannelData?[0], pcm.format.channelCount == 1 else {
                sink.finish(throwing: RelayError.audioFormat)
                return
            }
            let data = Array(UnsafeBufferPointer(start: samples, count: Int(pcm.frameLength)))
            sink.yield(VoiceBlock(samples: data, rate: pcm.format.sampleRate))
        }
        return stream
    }

    func stop() { synthesizer.stopSpeaking(at: .immediate) }
}
