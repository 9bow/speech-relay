import Foundation

enum Language: String, Identifiable, CaseIterable, Sendable {
    case korean = "ko-KR"
    case english = "en-US"
    case japanese = "ja-JP"
    case chinese = "zh-CN"
    case spanish = "es-ES"
    case french = "fr-FR"
    case german = "de-DE"

    var id: String { rawValue }
    var locale: Locale { Locale(identifier: rawValue) }
    var name: String {
        AppLanguage.current.locale.localizedString(forLanguageCode: String(rawValue.prefix(2))) ?? rawValue
    }

    var example: String {
        switch self {
        case .korean: "안녕하세요. 오늘 회의를 시작하겠습니다."
        case .english: "Hello everyone. Let's start today's meeting."
        case .japanese: "こんにちは。今日の会議を始めましょう。"
        case .chinese: "大家好，我们开始今天的会议吧。"
        case .spanish: "Buenos días. Vamos a comenzar la reunión de hoy."
        case .french: "Bonjour à tous. Commençons la réunion."
        case .german: "Guten Morgen. Beginnen wir mit der Besprechung."
        }
    }
}

struct RelayError: LocalizedError, Equatable {
    private let key: String
    var message: String { ui(key) }

    init(_ message: String) { self.key = message }
    var errorDescription: String? { message }

    static let overload = RelayError("처리가 밀려 송출을 중지했습니다. 잠시 후 다시 시작해 주세요.")
    static let deviceChanged = RelayError("오디오 장치가 변경되었습니다. 장치를 확인하고 다시 시작해 주세요.")
    static let noReader = RelayError("수신 앱이 연결되지 않았습니다. 회의 앱의 마이크 권한을 확인하고 Speech Relay Mic을 다시 선택하세요.")
    static let physicalOutput = RelayError("Mac의 출력을 실제 스피커나 이어폰으로 설정하세요.")
    static let noSpeech = RelayError("인식된 문장이 없습니다. 입력 언어와 음성을 확인해 주세요.")
    static let audioFormat = RelayError("지원하지 않는 오디오 형식입니다.")
    static let noVoice = RelayError("시스템 설정에서 해당 언어의 음성을 설치해 주세요.")
    static let cosy = RelayError("CosyVoice 합성에 실패했습니다. 설정 > 목소리에서 녹음 파일을 확인하거나 모델을 다시 다운로드하세요.")
    static let phonon = RelayError("Phonon 음성을 만들 수 없습니다. 앱을 다시 설치하거나 설정에서 Apple 음성을 선택해 주세요.")
    static let translationPack = RelayError("선택한 언어의 번역 팩이 필요합니다.")
    static let missingModel = RelayError("설정 > 모델에서 선택한 MLX 모델을 먼저 다운로드하세요.")
    static let invalidModel = RelayError("MLX 모델 파일이 손상되었습니다. 설정에서 모델을 삭제하고 다시 다운로드하세요.")
}
