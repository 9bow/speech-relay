import AVFoundation
import Translation

extension TranslationModel {
    @available(macOS 26.4, *)
    var strategy: TranslationSession.Strategy { self == .highFidelity ? .highFidelity : .lowLatency }

    func configuration(source: Language, target: Language) -> TranslationSession.Configuration {
        let from = source.locale.language
        let to = target.locale.language
        if #available(macOS 26.4, *) {
            return .init(source: from, target: to, preferredStrategy: strategy)
        }
        return .init(source: from, target: to)
    }

    func status(source: Language, target: Language) async -> LanguageAvailability.Status {
        let availability: LanguageAvailability
        if #available(macOS 26.4, *) {
            availability = LanguageAvailability(preferredStrategy: strategy)
        } else {
            availability = LanguageAvailability()
        }
        return await availability.status(from: source.locale.language, to: target.locale.language)
    }
}

@MainActor
final class AppleTranslator: Translating {
    // TranslationSession is not Sendable. The interpreter has one serial translation consumer.
    private nonisolated(unsafe) let session: TranslationSession

    init(source: Language, target: Language, model: TranslationModel = .lowLatency) async throws {
        guard source != target else { throw RelayError("입력과 출력 언어를 다르게 선택해 주세요.") }
        guard !model.isMLX, model != .highFidelity || TranslationModel.supportsHighFidelity else {
            throw RelayError("선택한 번역 모델을 사용할 수 없습니다.")
        }
        let from = source.locale.language
        let to = target.locale.language
        switch await model.status(source: source, target: target) {
        case .installed: break
        case .supported: throw RelayError.translationPack
        default: throw RelayError("이 언어 조합은 Apple 번역에서 지원하지 않습니다.")
        }
        if #available(macOS 26.4, *) {
            session = TranslationSession(installedSource: from, target: to, preferredStrategy: model.strategy)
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
final class AppleVoice: OutputVoice {
    private let synthesizer = AVSpeechSynthesizer()
    let voice: AVSpeechSynthesisVoice

    static func choices(for language: Language) -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language == language.rawValue && !$0.voiceTraits.contains(.isNoveltyVoice) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func label(_ voice: AVSpeechSynthesisVoice) -> String {
        switch voice.quality {
        case .enhanced: voice.name + " (" + ui("고품질") + ")"
        case .premium: voice.name + " (" + ui("프리미엄") + ")"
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

    var identity: (name: String, id: String) { (Self.label(voice), voice.identifier) }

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
