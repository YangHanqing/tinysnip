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
        XCTAssertEqual(settings.redactStyle, .mosaic)
        XCTAssertEqual(settings.redactLevel, .medium)
        XCTAssertFalse(settings.redactTextOnly)
        XCTAssertEqual(settings.aiTranslationEndpoint, "")
        XCTAssertEqual(settings.aiTranslationModel, "")
        XCTAssertEqual(settings.aiThinkingMode, .followDefault)
        XCTAssertFalse(settings.hasAIEndpointAndModel)

        let customShortcut = Shortcut(keyCode: UInt32(kVK_ANSI_4), modifiers: UInt32(cmdKey | shiftKey), keyLabel: "4")
        settings.showMenuBarIcon = false
        settings.appearance = .dark
        settings.checkForUpdates = false
        settings.shortcut = customShortcut
        settings.redactStyle = .mosaic
        settings.redactLevel = .heavy
        settings.redactTextOnly = true
        settings.aiTranslationEndpoint = "https://api.example.com/v1"
        settings.aiTranslationModel = "gpt-4o-mini"
        settings.aiThinkingMode = .minimize

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertFalse(reloaded.showMenuBarIcon)
        XCTAssertEqual(reloaded.appearance, .dark)
        XCTAssertFalse(reloaded.checkForUpdates)
        XCTAssertEqual(reloaded.shortcut, customShortcut)
        XCTAssertEqual(reloaded.redactStyle, .mosaic)
        XCTAssertEqual(reloaded.redactLevel, .heavy)
        XCTAssertTrue(reloaded.redactTextOnly)
        XCTAssertEqual(reloaded.aiTranslationEndpoint, "https://api.example.com/v1")
        XCTAssertEqual(reloaded.aiTranslationModel, "gpt-4o-mini")
        XCTAssertEqual(reloaded.aiThinkingMode, .minimize)
        XCTAssertTrue(reloaded.hasAIEndpointAndModel)
        XCTAssertEqual(reloaded.aiKeychainAccount, "https://api.example.com/v1/chat/completions")

        defaults.set("unknown-mode", forKey: "aiThinkingMode")
        XCTAssertEqual(AppSettings(defaults: defaults).aiThinkingMode, .followDefault)
    }

    func testPrivacyCoverIsDefaultWithoutOverwritingSavedRedactChoices() {
        let suite = "cn.hqyang.TinySnip.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let key = "redactStyle"
        XCTAssertEqual(AppSettings(defaults: nil).redactStyle, .mosaic)
        XCTAssertEqual(AppSettings(defaults: defaults).redactStyle, .mosaic)
        XCTAssertEqual(CaptureSessionState().selectedRedactStyle, .mosaic)
        XCTAssertNil(defaults.object(forKey: key))

        for (rawValue, style): (String, RedactStyle) in [("blur", .blur), ("mosaic", .mosaic)] {
            defaults.set(rawValue, forKey: key)
            XCTAssertEqual(AppSettings(defaults: defaults).redactStyle, style)
            XCTAssertEqual(defaults.string(forKey: key), rawValue)
        }

        for rawValue in ["not-a-style", RedactStyle.solidCover.rawValue] {
            defaults.set(rawValue, forKey: key)
            XCTAssertEqual(AppSettings(defaults: defaults).redactStyle, .mosaic)
        }

        let settings = AppSettings(defaults: defaults)
        settings.redactStyle = .blur
        settings.redactStyle = .solidCover
        XCTAssertEqual(defaults.string(forKey: key), "blur")
    }

    func testSessionRedactPreferencesPersistAcrossSessions() {
        let suite = "cn.hqyang.TinySnip.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        let session1 = CaptureSessionState(
            redactStyle: settings.redactStyle,
            redactLevel: settings.redactLevel,
            redactTextOnly: settings.redactTextOnly,
            onRedactPreferenceChanged: { style, level in
                settings.redactStyle = style
                settings.redactLevel = level
            },
            onRedactTextOnlyChanged: { settings.redactTextOnly = $0 }
        )
        XCTAssertEqual(session1.selectedRedactStyle, .mosaic)
        XCTAssertEqual(session1.selectedRedactLevel, .medium)
        XCTAssertFalse(session1.redactTextOnly)

        session1.selectedRedactStyle = .blur
        session1.selectedRedactLevel = .heavy
        session1.redactTextOnly = true

        let reloadedSettings = AppSettings(defaults: defaults)
        let session2 = CaptureSessionState(
            redactStyle: reloadedSettings.redactStyle,
            redactLevel: reloadedSettings.redactLevel,
            redactTextOnly: reloadedSettings.redactTextOnly,
            onRedactPreferenceChanged: { style, level in
                reloadedSettings.redactStyle = style
                reloadedSettings.redactLevel = level
            },
            onRedactTextOnlyChanged: { reloadedSettings.redactTextOnly = $0 }
        )
        XCTAssertEqual(session2.selectedRedactStyle, .blur)
        XCTAssertEqual(session2.selectedRedactLevel, .heavy)
        XCTAssertTrue(session2.redactTextOnly)

        session2.selectedRedactLevel = .light
        XCTAssertEqual(AppSettings(defaults: defaults).redactLevel, .light)
    }

    func testRedactLevelAppliesToTheCurrentOperationNotOnlyFutureOnes() {
        let session = CaptureSessionState()
        let older = Annotation(kind: .redact(
            style: .mosaic,
            level: .light,
            rect: CGRect(x: 10, y: 10, width: 40, height: 24)
        ))
        let justMade = Annotation(kind: .redact(
            style: .mosaic,
            level: .medium,
            rect: CGRect(x: 80, y: 30, width: 50, height: 24)
        ))
        session.commitAnnotation(older)
        session.commitAnnotation(justMade)

        session.selectedRedactLevel = .heavy
        XCTAssertTrue(session.applySelectedRedactLevelToLiveTargets())
        XCTAssertEqual(redactLevel(of: session.annotations[0]), .light)
        XCTAssertEqual(redactLevel(of: session.annotations[1]), .heavy)

        // Repeating the same level must not push another undo snapshot.
        XCTAssertFalse(session.applySelectedRedactLevelToLiveTargets())
        XCTAssertTrue(session.undo())
        XCTAssertEqual(redactLevel(of: session.annotations[1]), .medium)
        XCTAssertEqual(session.selectedRedactLevel, .heavy)

        // The mosaic just operated on still follows the picker after undo.
        XCTAssertTrue(session.applySelectedRedactLevelToLiveTargets())
        XCTAssertEqual(redactLevel(of: session.annotations[1]), .heavy)

        session.noteAnnotationFocused(older.id)
        XCTAssertEqual(session.selectedRedactLevel, .light)
        session.selectedRedactLevel = .heavy
        XCTAssertTrue(session.applySelectedRedactLevelToLiveTargets())
        XCTAssertEqual(redactLevel(of: session.annotations[0]), .heavy)
        XCTAssertEqual(redactLevel(of: session.annotations[1]), .heavy)

        let batch = [
            Annotation(kind: .redact(style: .blur, level: .heavy, rect: CGRect(x: 12, y: 80, width: 36, height: 16))),
            Annotation(kind: .redact(style: .blur, level: .heavy, rect: CGRect(x: 60, y: 80, width: 36, height: 16)))
        ]
        session.commitAnnotations(batch)
        session.selectedRedactLevel = .light
        XCTAssertTrue(session.applySelectedRedactLevelToLiveTargets())
        XCTAssertEqual(redactLevel(of: session.annotations[0]), .heavy)
        XCTAssertEqual(redactLevel(of: session.annotations[1]), .heavy)
        XCTAssertEqual(redactLevel(of: session.annotations[2]), .light)
        XCTAssertEqual(redactLevel(of: session.annotations[3]), .light)

        session.commitAnnotation(Annotation(kind: .text(
            origin: CGPoint(x: 20, y: 120),
            text: "note",
            color: .red,
            fontSize: 18
        )))
        session.selectedRedactLevel = .medium
        XCTAssertTrue(session.applySelectedRedactLevelToLiveTargets())
        XCTAssertEqual(redactLevel(of: session.annotations[0]), .heavy)
        XCTAssertEqual(redactLevel(of: session.annotations[1]), .heavy)
        XCTAssertEqual(redactLevel(of: session.annotations[2]), .medium)
        XCTAssertEqual(redactLevel(of: session.annotations[3]), .medium)
    }

    private func redactLevel(of annotation: Annotation) -> RedactLevel? {
        guard case let .redact(_, level, _) = annotation.kind else { return nil }
        return level
    }

    func testAPIKeyStatusUsesOnlyPerEndpointPreferences() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let endpoint = "https://example.test/v1/chat/completions?tenant=fixture"
        let sibling = "https://other.test/v1/chat/completions"
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.aiKeyStatus(for: endpoint), .unknown)
        settings.recordAIKeyStatus(.saved, for: endpoint)
        XCTAssertEqual(AppSettings(defaults: defaults).aiKeyStatus(for: endpoint), .saved)
        XCTAssertEqual(AppSettings(defaults: defaults).aiKeyStatus(for: sibling), .unknown)
        XCTAssertEqual(defaults.dictionary(forKey: "aiKeyStatuses")?.count, 1)
        XCTAssertNil(defaults.dictionary(forKey: "aiKeyStatuses")?[endpoint])
        settings.recordAIKeyStatus(.removed, for: endpoint)
        XCTAssertEqual(AppSettings(defaults: defaults).aiKeyStatus(for: endpoint), .removed)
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

@MainActor
final class HotKeyRegistrationTests: XCTestCase {
    @MainActor
    private final class Rig {
        var occupied: [Shortcut] = []
        var registered: [UInt32: Shortcut] = [:]
        var ticks: [HotKeyCenter.RetryAction] = []
        var cancelledTimers = 0
        var registrationCounts: [Int] = []
        lazy var center = HotKeyCenter(
            registrar: { [unowned self] shortcut, id in
                registrationCounts.append(registered.count)
                guard !occupied.contains(where: { matches($0, shortcut) }),
                      !registered.values.contains(where: { matches($0, shortcut) }) else { return nil }
                registered[id] = shortcut
                return { [unowned self] in registered.removeValue(forKey: id) }
            },
            scheduleRetry: { [unowned self] tick in
                ticks.append(tick)
                return { [unowned self] in cancelledTimers += 1 }
            }
        )

        private func matches(_ lhs: Shortcut, _ rhs: Shortcut) -> Bool {
            lhs.keyCode == rhs.keyCode && lhs.modifiers == rhs.modifiers
        }
    }

    private let custom = Shortcut(keyCode: UInt32(kVK_ANSI_4), modifiers: UInt32(cmdKey | shiftKey), keyLabel: "4")

    func testOccupiedDefaultLeavesTheCustomShortcutUsable() throws {
        let rig = Rig()
        XCTAssertTrue(rig.center.registerKeepingRetry(custom))
        let oldID = try XCTUnwrap(rig.registered.keys.first)
        rig.occupied = [.standard]
        XCTAssertFalse(rig.center.register(.standard))
        XCTAssertEqual(rig.registered, [oldID: custom])
        XCTAssertNil(rig.center.conflict)

        var delivered = 0
        rig.center.action = { delivered += 1 }
        rig.center.receiveHotKey(eventID: oldID)
        XCTAssertEqual(delivered, 1)
    }

    func testRestoringDefaultCancelsOlderStartupRetryEvenIfItsTickWasQueued() throws {
        let rig = Rig()
        rig.occupied = [custom]
        XCTAssertFalse(rig.center.registerKeepingRetry(custom))
        XCTAssertEqual(rig.center.conflict, custom)
        let queuedRetry = try XCTUnwrap(rig.ticks.first)

        XCTAssertTrue(rig.center.register(.standard))
        XCTAssertNil(rig.center.conflict)
        XCTAssertEqual(rig.cancelledTimers, 1)
        let defaultID = try XCTUnwrap(rig.registered.keys.first)
        rig.occupied = []
        let attemptsBeforeTick = rig.registrationCounts.count
        queuedRetry()
        XCTAssertEqual(rig.registered, [defaultID: .standard])
        XCTAssertEqual(rig.registrationCounts.count, attemptsBeforeTick)
    }

    func testSuccessfulReplacementReservesNewKeyBeforeReleasingOldAndIgnoresOldEvent() throws {
        let rig = Rig()
        XCTAssertTrue(rig.center.registerKeepingRetry(custom))
        let oldID = try XCTUnwrap(rig.registered.keys.first)
        XCTAssertTrue(rig.center.register(.standard))
        XCTAssertEqual(rig.registrationCounts, [0, 1])
        let newID = try XCTUnwrap(rig.registered.keys.first)
        XCTAssertNotEqual(newID, oldID)
        XCTAssertEqual(rig.registered, [newID: .standard])

        var delivered = 0
        rig.center.action = { delivered += 1 }
        rig.center.receiveHotKey(eventID: oldID)
        XCTAssertEqual(delivered, 0)
        rig.center.receiveHotKey(eventID: newID)
        XCTAssertEqual(delivered, 1)
    }

    func testStartupRetryStaysPendingAfterFailedSettingsChangeAndSucceedsWhenReleased() throws {
        let rig = Rig()
        rig.occupied = [custom, .standard]
        XCTAssertFalse(rig.center.registerKeepingRetry(custom))
        let tick = try XCTUnwrap(rig.ticks.first)
        XCTAssertFalse(rig.center.register(.standard))
        XCTAssertEqual(rig.center.conflict, custom)
        XCTAssertEqual(rig.cancelledTimers, 0)
        rig.occupied = [.standard]
        tick()
        XCTAssertEqual(Array(rig.registered.values), [custom])
        XCTAssertNil(rig.center.conflict)
        XCTAssertEqual(rig.cancelledTimers, 1)
    }

    func testRecordingPauseInvalidatesQueuedRetryWithoutLosingSavedShortcutOnRestore() throws {
        let rig = Rig()
        rig.occupied = [custom]
        XCTAssertFalse(rig.center.registerKeepingRetry(custom))
        let queuedRetry = try XCTUnwrap(rig.ticks.first)
        rig.center.pause()
        rig.occupied = []
        queuedRetry()
        XCTAssertTrue(rig.registered.isEmpty)
        XCTAssertNil(rig.center.conflict)
        XCTAssertEqual(rig.cancelledTimers, 1)

        XCTAssertTrue(rig.center.registerKeepingRetry(custom))
        XCTAssertEqual(Array(rig.registered.values), [custom])
    }

    func testAChangedDisplayLabelDoesNotRequireDuplicateOSRegistration() throws {
        let rig = Rig()
        XCTAssertTrue(rig.center.register(custom))
        let id = try XCTUnwrap(rig.registered.keys.first)
        let relabeled = Shortcut(keyCode: custom.keyCode, modifiers: custom.modifiers, keyLabel: "Relabeled")
        XCTAssertTrue(rig.center.register(relabeled))
        XCTAssertEqual(rig.registrationCounts, [0])
        XCTAssertEqual(rig.registered.keys.first, id)
    }
}
