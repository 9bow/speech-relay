import Foundation

enum AppLanguage: String, CaseIterable {
    case system, korean = "ko", english = "en", japanese = "ja", chinese = "zh-Hans"

    static var current: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: "appLanguage") ?? "") ?? .system
    }

    var resolved: Self {
        guard self == .system else { return self }
        let supported = Self.allCases.filter { $0 != .system }.map(\.rawValue)
        let preferred = Bundle.preferredLocalizations(from: supported, forPreferences: Locale.preferredLanguages)
        return preferred.first.flatMap(Self.init(rawValue:)) ?? .korean
    }

    var locale: Locale { Locale(identifier: resolved.rawValue) }

    var title: String {
        switch self {
        case .system: ui("시스템 설정 따르기")
        case .korean: "한국어"
        case .english: "English"
        case .japanese: "日本語"
        case .chinese: "简体中文"
        }
    }

    static let bundles = Dictionary(uniqueKeysWithValues: allCases.compactMap { language -> (Self, Bundle)? in
        guard let url = Bundle.main.url(forResource: language.rawValue, withExtension: "lproj"),
              let bundle = Bundle(url: url) else { return nil }
        return (language, bundle)
    })
}

func ui(_ key: String) -> String {
    AppLanguage.bundles[AppLanguage.current.resolved]?.localizedString(forKey: key, value: key, table: nil) ?? key
}
