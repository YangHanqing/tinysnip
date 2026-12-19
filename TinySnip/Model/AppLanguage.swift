import Foundation

/// An interface-only choice. Foundation resolves `AppleLanguages` before
/// either AppKit or SwiftUI constructs UI on the next launch.
enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case en
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case ja, ko, de, fr, es

    private static let choiceKey = "tinySnip.interfaceLanguage"
    private static let launchKey = "AppleLanguages"

    var id: Self { self }

    var title: String {
        switch self {
        case .system: String(localized: "跟随系统")
        case .en: "English"
        case .zhHans: "简体中文"
        case .zhHant: "繁體中文"
        case .ja: "日本語"
        case .ko: "한국어"
        case .de: "Deutsch"
        case .fr: "Français"
        case .es: "Español"
        }
    }

    static func load(from defaults: UserDefaults?) -> Self {
        defaults?.string(forKey: choiceKey).flatMap(Self.init(rawValue:)) ?? .system
    }

    func save(to defaults: UserDefaults?) {
        guard let defaults else { return }
        defaults.set(rawValue, forKey: Self.choiceKey)
        if self == .system {
            defaults.removeObject(forKey: Self.launchKey)
        } else {
            defaults.set([rawValue], forKey: Self.launchKey)
        }
    }

    /// OCR priorities and translation targets must not inherit the app's
    /// interface override. Consult the system preference without mutating it.
    static var systemPreferredLanguages: [String] {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return Locale.preferredLanguages
        }
        let global = CFPreferencesCopyValue(
            launchKey as CFString, kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser, kCFPreferencesAnyHost
        ) as? [String]
        if let global, !global.isEmpty { return global }
        return [Locale.current.identifier]
    }
}
