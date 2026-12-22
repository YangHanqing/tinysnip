import Foundation
import CryptoKit
import Carbon.HIToolbox
import Observation

enum AppAppearance: String, CaseIterable, Identifiable, Sendable {
    case system, light, dark
    var id: Self { self }
    var title: String {
        switch self {
        case .system: return String(localized: "跟随系统")
        case .light: return String(localized: "浅色")
        case .dark: return String(localized: "深色")
        }
    }
}

/// A global shortcut as Carbon wants it, plus the key's label for display.
struct Shortcut: Codable, Equatable, Sendable {
    var keyCode: UInt32
    var modifiers: UInt32
    var keyLabel: String

    static let standard = Shortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(cmdKey | controlKey), keyLabel: "A")

    var display: String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + keyLabel
    }
}

@MainActor
@Observable
final class AppSettings {
    static let shared: AppSettings = {
        // The hosted suite creates the SwiftUI App before its delegate returns.
        // Isolate that path too, so tests cannot load user settings or insert the menu item.
        return AppSettings(defaults: AppDelegate.isTesting ? nil : .standard)
    }()

    @ObservationIgnored private let defaults: UserDefaults?

    var showMenuBarIcon: Bool { didSet { defaults?.set(showMenuBarIcon, forKey: Keys.showMenuBarIcon) } }
    var appearance: AppAppearance { didSet { defaults?.set(appearance.rawValue, forKey: Keys.appearance) } }
    var interfaceLanguage: AppLanguage {
        didSet {
            if interfaceLanguage != oldValue { interfaceLanguage.save(to: defaults) }
        }
    }
    /// Ask GitHub for a newer release once every 30 days (`UpdateChecker`).
    var checkForUpdates: Bool { didSet { defaults?.set(checkForUpdates, forKey: Keys.checkForUpdates) } }
    var shortcut: Shortcut {
        didSet { defaults?.set(try? JSONEncoder().encode(shortcut), forKey: Keys.shortcut) }
    }
    var redactStyle: RedactStyle {
        didSet {
            if redactStyle.canBePreference { defaults?.set(redactStyle.rawValue, forKey: Keys.redactStyle) }
        }
    }
    var redactLevel: RedactLevel {
        didSet { defaults?.set(redactLevel.rawValue, forKey: Keys.redactLevel) }
    }
    var redactTextOnly: Bool {
        didSet { defaults?.set(redactTextOnly, forKey: Keys.redactTextOnly) }
    }
    /// Best-known state from explicit key operations. No Keychain access is
    /// needed to render settings, even with a locked or legacy Keychain.
    enum AIKeyStatus: String { case unknown, saved, removed }

    func aiKeyStatus(for account: String) -> AIKeyStatus {
        AIKeyStatus(rawValue: aiKeyStatuses[keyStatusID(for: account)] ?? "") ?? .unknown
    }

    func recordAIKeyStatus(_ status: AIKeyStatus, for account: String) {
        aiKeyStatuses[keyStatusID(for: account)] = status.rawValue
    }

    // Only keep a status identifier, not a second plaintext copy of the
    // endpoint (whose query can itself contain credentials).
    private func keyStatusID(for account: String) -> String {
        SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private var aiKeyStatuses: [String: String] {
        didSet { defaults?.set(aiKeyStatuses, forKey: Keys.aiKeyStatuses) }
    }

    var aiTranslationEnabled: Bool {
        didSet { defaults?.set(aiTranslationEnabled, forKey: Keys.aiTranslationEnabled) }
    }

    var aiTranslationEndpoint: String {
        didSet { defaults?.set(aiTranslationEndpoint, forKey: Keys.aiTranslationEndpoint) }
    }
    var aiTranslationModel: String {
        didSet { defaults?.set(aiTranslationModel, forKey: Keys.aiTranslationModel) }
    }
    var aiThinkingMode: AIThinkingMode {
        didSet { defaults?.set(aiThinkingMode.rawValue, forKey: Keys.aiThinkingMode) }
    }

    var hasAIEndpointAndModel: Bool {
        !aiTranslationEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !aiTranslationModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (try? AITranslationService.resolvedEndpointURL(aiTranslationEndpoint)) != nil
    }

    var isLocalhostAIEndpoint: Bool {
        guard let url = try? AITranslationService.resolvedEndpointURL(aiTranslationEndpoint),
              let host = url.host else { return false }
        return AITranslationService.isLocalhost(host)
    }

    var aiKeychainAccount: String {
        if let resolved = try? AITranslationService.resolvedEndpointURL(aiTranslationEndpoint) {
            return resolved.absoluteString
        }
        return aiTranslationEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        interfaceLanguage = AppLanguage.load(from: defaults)
        aiKeyStatuses = defaults?.dictionary(forKey: Keys.aiKeyStatuses) as? [String: String] ?? [:]
        showMenuBarIcon = defaults?.object(forKey: Keys.showMenuBarIcon) as? Bool ?? (defaults != nil)
        appearance = defaults?.string(forKey: Keys.appearance).flatMap(AppAppearance.init) ?? .system
        checkForUpdates = defaults?.object(forKey: Keys.checkForUpdates) as? Bool ?? (defaults != nil)
        shortcut = defaults?.data(forKey: Keys.shortcut).flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) } ?? .standard
        redactStyle = RedactStyle.preference(savedRawValue: defaults?.string(forKey: Keys.redactStyle))
        redactLevel = defaults?.string(forKey: Keys.redactLevel).flatMap(RedactLevel.init(rawValue:)) ?? .medium
        redactTextOnly = defaults?.object(forKey: Keys.redactTextOnly) as? Bool ?? false
        aiTranslationEnabled = defaults?.object(forKey: Keys.aiTranslationEnabled) as? Bool ?? true
        aiTranslationEndpoint = defaults?.string(forKey: Keys.aiTranslationEndpoint) ?? ""
        aiTranslationModel = defaults?.string(forKey: Keys.aiTranslationModel) ?? ""
        aiThinkingMode = defaults?.string(forKey: Keys.aiThinkingMode)
            .flatMap(AIThinkingMode.init(rawValue:)) ?? .followDefault
    }

    private enum Keys {
        static let showMenuBarIcon = "showMenuBarIcon"
        static let appearance = "appearance"
        static let shortcut = "shortcut"
        static let checkForUpdates = "checkForUpdates"
        static let redactStyle = "redactStyle"
        static let redactLevel = "redactLevel"
        static let redactTextOnly = "redactTextOnly"
        static let aiKeyStatuses = "aiKeyStatuses"
        static let aiTranslationEnabled = "aiTranslationEnabled"
        static let aiTranslationEndpoint = "aiTranslationEndpoint"
        static let aiTranslationModel = "aiTranslationModel"
        static let aiThinkingMode = "aiThinkingMode"
    }
}
