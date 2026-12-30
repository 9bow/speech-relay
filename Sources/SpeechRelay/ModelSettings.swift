import Foundation
import OSTCore

enum RecognitionModel: String, CaseIterable, Sendable {
    case speech
    case dictation
    case qwen4 = "mlx-community/Qwen3-ASR-0.6B-4bit"
    case qwen6 = "mlx-community/Qwen3-ASR-0.6B-6bit"

    var title: String {
        switch self {
        case .speech: "Apple Speech"
        case .dictation: "Apple Dictation"
        case .qwen4: "Qwen3 ASR 0.6B 4-bit (MLX)"
        case .qwen6: "Qwen3 ASR 0.6B 6-bit (MLX)"
        }
    }

    var isMLX: Bool { self == .qwen4 || self == .qwen6 }
    var supportsKeywords: Bool { self != .speech }
}

enum TranslationModel: String, CaseIterable, Sendable {
    case lowLatency
    case highFidelity
    case qwenSmall = "mlx-community/Qwen3-0.6B-4bit"
    case qwenLarge = "mlx-community/Qwen3-1.7B-4bit"

    var title: String {
        switch self {
        case .lowLatency: ui("Apple 번역 - 저지연")
        case .highFidelity: ui("Apple 번역 - 고품질 우선")
        case .qwenSmall: "Qwen3 0.6B 4-bit (MLX)"
        case .qwenLarge: "Qwen3 1.7B 4-bit (MLX)"
        }
    }

    var isMLX: Bool { self == .qwenSmall || self == .qwenLarge }
    static var supportsHighFidelity: Bool {
        if #available(macOS 26.4, *) { return true }
        return false
    }
}

extension Language {
    var mlxLanguage: SupportedLanguage? {
        switch self {
        case .korean: .korean
        case .english: .english
        case .japanese: .japanese
        case .chinese: .chineseSimplified
        default: nil
        }
    }
}

struct ModelSettings: Equatable, Sendable {
    var recognition: RecognitionModel = .speech
    var translation: TranslationModel = .lowLatency
    var keywords = ""

    var terms: [String] { TranscriptionVocabulary.terms(from: keywords) }
    var activeTerms: [String] { recognition.supportsKeywords ? terms : [] }

    func issue(source: Language, target: Language) -> String? {
        if recognition.isMLX && source.mlxLanguage == nil {
            return ui("Qwen3 받아쓰기는 한국어, 영어, 일본어, 중국어를 지원합니다.")
        }
        if translation.isMLX && (source.mlxLanguage == nil || target.mlxLanguage == nil) {
            return ui("Qwen3 번역은 한국어, 영어, 일본어, 중국어 사이에서 사용할 수 있습니다.")
        }
        if translation == .highFidelity && !TranslationModel.supportsHighFidelity {
            return ui("고품질 우선 번역은 macOS 26.4 이상에서 사용할 수 있습니다.")
        }
        return nil
    }

    static func load(from values: [String: String], source: Language, target: Language) -> Self {
        let speech = values["asr.\(source.id)"].flatMap(RecognitionModel.init)
        let translator = values["mt.\(source.id).\(target.id)"].flatMap(TranslationModel.init)
        return Self(recognition: speech ?? .speech, translation: translator ?? .lowLatency,
                    keywords: values["terms.\(source.id)"] ?? "")
    }

    func store(in values: inout [String: String], source: Language, target: Language) {
        values["asr.\(source.id)"] = recognition.rawValue
        values["mt.\(source.id).\(target.id)"] = translation.rawValue
        values["terms.\(source.id)"] = terms.joined(separator: "\n")
    }
}
