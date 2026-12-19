import Foundation
import XCTest
@testable import TinySnip

final class InterfaceLanguageTests: XCTestCase {
    @MainActor
    func testGeneralSettingsPickerPersistsAppOnlyOverrideAndCanRestoreSystem() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.interfaceLanguage, .system)
        for language in AppLanguage.allCases where language != .system {
            settings.interfaceLanguage = language
            XCTAssertEqual(defaults.persistentDomain(forName: name)?["AppleLanguages"] as? [String], [language.rawValue])
            XCTAssertEqual(AppSettings(defaults: defaults).interfaceLanguage, language)
        }

        settings.interfaceLanguage = .system
        XCTAssertEqual(AppSettings(defaults: defaults).interfaceLanguage, .system)
        XCTAssertNil(defaults.persistentDomain(forName: name)?["AppleLanguages"])
    }

    @MainActor
    func testInterfacePreferenceDoesNotChangeExplicitTranslationTarget() {
        let settings = AppSettings(defaults: nil)
        let prior = LanguageTools.defaultTarget(forSource: "en", preferred: ["en", "fr"])
        settings.interfaceLanguage = .ja
        XCTAssertEqual(LanguageTools.defaultTarget(forSource: "en", preferred: ["en", "fr"]), prior)
    }
}
