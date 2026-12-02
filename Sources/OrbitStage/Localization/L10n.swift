import Foundation

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case english
    case chinese

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return L10n.isChinese ? "跟随系统" : "System"
        case .english: return "English"
        case .chinese: return "简体中文"
        }
    }
}

enum L10n {
    static var selectedLanguage: AppLanguage {
        get {
            if let raw = UserDefaults.standard.string(forKey: "OrbitStage.language"),
               let lang = AppLanguage(rawValue: raw) {
                return lang
            }
            return .system
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "OrbitStage.language")
        }
    }

    static var isChinese: Bool {
        switch selectedLanguage {
        case .english: return false
        case .chinese: return true
        case .system:
            return Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") ?? false
        }
    }

    static func t(_ en: String, _ zh: String) -> String {
        isChinese ? zh : en
    }
}
