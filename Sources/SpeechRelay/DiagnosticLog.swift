import Foundation

// Use a fixed schema. Never serialize errors, user-entered strings, paths or media.
struct DiagnosticLog {
    enum Event: String, Codable {
        case settingsSaved, microphoneEnabled, microphoneDisabled, receiverConnected, receiverDisconnected
        case downloadStarted, downloadCompleted, downloadFailed, downloadCancelled, modelDeleted
        case starting, translatorReady, recognizerReady, listening, translated, queued, stopped
        case routeChanged, failed, saveFailed
    }

    // RelayError bridges different failures to the same NSError code. Keep only allowlisted reasons.
    enum Failure: String, Encodable {
        case overload, deviceChanged, noReader, physicalOutput, noSpeech, audioFormat, noVoice, phonon
        case translationPack, missingModel, invalidModel, other

        init(_ error: Error) {
            guard let error = error as? RelayError else { self = .other; return }
            switch error {
            case .overload: self = .overload
            case .deviceChanged: self = .deviceChanged
            case .noReader: self = .noReader
            case .physicalOutput: self = .physicalOutput
            case .noSpeech: self = .noSpeech
            case .audioFormat: self = .audioFormat
            case .noVoice: self = .noVoice
            case .phonon: self = .phonon
            case .translationPack: self = .translationPack
            case .missingModel: self = .missingModel
            case .invalidModel: self = .invalidModel
            default: self = .other
            }
        }
    }

    struct Entry: Encodable {
        let time: Date
        let event: Event
        let source: Language.RawValue
        let target: Language.RawValue
        let recognition: RecognitionModel.RawValue
        let translation: TranslationModel.RawValue
        let output: Output
        let hasDefaultInput: Bool
        let hasReader: Bool
        let milliseconds: Int?
        let errorCode: Int?
        let failure: Failure?

        enum Output: String, Encodable { case preview, aggregate, driver, cable }
    }

    private(set) var entries = [Entry]()

    mutating func append(_ entry: Entry) {
        entries.append(entry)
        if entries.count > 200 { entries.removeFirst() }
    }

    func write(to url: URL) throws {
        struct Report: Encodable {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            let os = ProcessInfo.processInfo.operatingSystemVersionString
            let events: [Entry]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(Report(events: entries)).write(to: url, options: .atomic)
    }
}
