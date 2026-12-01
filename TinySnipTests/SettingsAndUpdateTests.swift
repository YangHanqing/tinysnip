import Carbon.HIToolbox
import XCTest
@testable import TinySnip

@MainActor
final class SettingsAndUpdateTests: XCTestCase {
    func testAppSettingsPersistenceRoundTrip() {
        let suite = "cn.hqyang.TinySnip.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        XCTAssertTrue(settings.showMenuBarIcon)
        XCTAssertEqual(settings.appearance, .system)
        XCTAssertTrue(settings.checkForUpdates)
        XCTAssertEqual(settings.shortcut, .standard)

        let customShortcut = Shortcut(keyCode: UInt32(kVK_ANSI_4), modifiers: UInt32(cmdKey | shiftKey), keyLabel: "4")
        settings.showMenuBarIcon = false
        settings.appearance = .dark
        settings.checkForUpdates = false
        settings.shortcut = customShortcut

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertFalse(reloaded.showMenuBarIcon)
        XCTAssertEqual(reloaded.appearance, .dark)
        XCTAssertFalse(reloaded.checkForUpdates)
        XCTAssertEqual(reloaded.shortcut, customShortcut)
    }

    func testUpdateCheckerVersionParsingAndReleaseValidation() throws {
        XCTAssertEqual(UpdateChecker.parseVersion("v0.2.1"), [0, 2, 1])
        XCTAssertEqual(UpdateChecker.parseVersion("1.0"), [1, 0])
        XCTAssertNil(UpdateChecker.parseVersion("v1.0.0-beta"))

        XCTAssertTrue(UpdateChecker.isNewer([0, 2, 0], than: [0, 1, 9]))
        XCTAssertFalse(UpdateChecker.isNewer([0, 1, 0], than: [0, 1, 0]))

        let validJSON = """
        {
          "tag_name": "v0.3.0",
          "html_url": "https://github.com/YangHanqing/tinysnip/releases/tag/v0.3.0",
          "draft": false,
          "prerelease": false
        }
        """.data(using: .utf8)!
        let release = try XCTUnwrap(UpdateChecker.parseRelease(validJSON))
        XCTAssertEqual(release.versionString, "0.3.0")
        XCTAssertEqual(release.page.absoluteString, "https://github.com/YangHanqing/tinysnip/releases/tag/v0.3.0")

        let untrustedURLJSON = """
        {
          "tag_name": "v0.3.0",
          "html_url": "https://evil.example.com/phish",
          "draft": false,
          "prerelease": false
        }
        """.data(using: .utf8)!
        let fallback = try XCTUnwrap(UpdateChecker.parseRelease(untrustedURLJSON))
        XCTAssertEqual(fallback.page, UpdateChecker.releasesPage)

        let draftJSON = """
        { "tag_name": "v0.3.0", "draft": true, "prerelease": false }
        """.data(using: .utf8)!
        XCTAssertNil(UpdateChecker.parseRelease(draftJSON))
    }
}
