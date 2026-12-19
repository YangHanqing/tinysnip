import AppKit
import CoreGraphics
import XCTest
@testable import TinySnip

@MainActor
final class CaptureStartupTests: XCTestCase {
    func testCurrentScreenIdentityIsFrozenAndMissingTargetNeverFallsBack() async throws {
        let fake = FakeCapture()
        let request = try ScreenCapturer.prepare(point: CGPoint(x: 2200, y: 40), using: fake.adapter)
        XCTAssertEqual(request.targets.map(\.id), [2])

        fake.displays.removeLast()
        fake.generation += 1
        do {
            _ = try await ScreenCapturer.capture(request, using: fake.adapter)
            XCTFail("removed target must not capture another display")
        } catch let error as ScreenCaptureError {
            guard case .displayLayoutChanged = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertEqual(fake.catalogCalls, 0)
        XCTAssertTrue(fake.attempts.isEmpty)
        XCTAssertThrowsError(try ScreenCapturer.prepare(point: CGPoint(x: 2200, y: 40), using: fake.adapter)) { error in
            guard case .displayNotFound = error as? ScreenCaptureError else { return XCTFail("Unexpected error: \(error)") }
        }
    }

    func testSingleDisplayErrorKeepsOtherCapturesOnlyOnStableLayout() async throws {
        let fake = FakeCapture()
        fake.fault = { id in
            if id == 2 { throw CocoaError(.fileReadUnknown) }
        }
        let request = try ScreenCapturer.prepare(point: nil, using: fake.adapter)
        let result = try await ScreenCapturer.capture(request, using: fake.adapter)
        XCTAssertEqual(fake.attempts, [1, 2])
        XCTAssertEqual(result.snapshots.map(\.displayID), [1])
        XCTAssertEqual(result.missedDisplayCount, 1)

        fake.available = [1]
        let recatalogued = try await ScreenCapturer.capture(request, using: fake.adapter)
        XCTAssertEqual(recatalogued.snapshots.map(\.displayID), [1])
        XCTAssertEqual(recatalogued.missedDisplayCount, 1)

        fake.available = [1, 2]
        fake.fault = { [unowned fake] id in
            if id == 2 {
                fake.displays.removeLast()
                fake.generation += 1
                throw CocoaError(.fileReadUnknown)
            }
        }
        do {
            _ = try await ScreenCapturer.capture(request, using: fake.adapter)
            XCTFail("an outdated layout must not deliver even a successful snapshot")
        } catch let error as ScreenCaptureError {
            guard case .displayLayoutChanged = error else { return XCTFail("Unexpected error: \(error)") }
        }
    }

    func testSameLayoutWithNewGenerationIsNotAnIdenticalCaptureContext() async throws {
        let fake = FakeCapture()
        let request = try ScreenCapturer.prepare(point: nil, using: fake.adapter)
        fake.fault = { [unowned fake] _ in fake.generation += 1 }
        do {
            _ = try await ScreenCapturer.capture(request, using: fake.adapter)
            XCTFail("the display cycle must invalidate the request even when frame and scale match")
        } catch let error as ScreenCaptureError {
            guard case .displayLayoutChanged = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertEqual(fake.attempts, [1])
    }

    func testSameDisplayIDWithDifferentFrameAndScaleIsNotAccepted() async throws {
        let fake = FakeCapture()
        let request = try ScreenCapturer.prepare(point: nil, using: fake.adapter)
        fake.fault = { [unowned fake] _ in
            fake.displays[0] = CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 960, height: 600), scale: 1.5)
        }
        do {
            _ = try await ScreenCapturer.capture(request, using: fake.adapter)
            XCTFail("ID equality is not sufficient when dimensions changed")
        } catch let error as ScreenCaptureError {
            guard case .displayLayoutChanged = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertEqual(fake.attempts, [1])
    }

    func testPermissionFailureDoesNotSilentlyReturnPartialScreens() async throws {
        let fake = FakeCapture()
        let request = try ScreenCapturer.prepare(point: nil, using: fake.adapter)
        fake.fault = { [unowned fake] id in
            if id == 2 {
                fake.permissionGranted = false
                throw CocoaError(.fileReadNoPermission)
            }
        }
        do {
            _ = try await ScreenCapturer.capture(request, using: fake.adapter)
            XCTFail("permission denial must terminate the whole request")
        } catch let error as ScreenCaptureError {
            guard case .permissionDenied = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertEqual(fake.attempts, [1, 2])

        // Permission can recover without a cached failure in the capture adapter.
        fake.permissionGranted = true
        fake.fault = { _ in }
        let recovered = try await ScreenCapturer.capture(request, using: fake.adapter)
        XCTAssertEqual(recovered.snapshots.map(\.displayID), [1, 2])
        XCTAssertEqual(recovered.missedDisplayCount, 0)
    }

    func testPermissionRevokedAfterTheSystemReturnsAnImageDiscardsTheCapture() async throws {
        let fake = FakeCapture()
        let request = try ScreenCapturer.prepare(point: nil, using: fake.adapter)
        fake.fault = { [unowned fake] id in
            if id == 2 { fake.permissionGranted = false }
        }
        do {
            _ = try await ScreenCapturer.capture(request, using: fake.adapter)
            XCTFail("A successful but now unauthorized image must not deliver a batch.")
        } catch let error as ScreenCaptureError {
            guard case .permissionDenied = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertEqual(fake.attempts, [1, 2])
    }

    func testFloatingResultWindowSnapsOnBothSidesOfMixedScaleDisplaySeam() throws {
        let primary = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let portrait = CGRect(x: 1920, y: 0, width: 900, height: 1440)
        let floatingBounds = CGRect(x: 1850, y: 30, width: 250, height: 120)
        let floatingLayer = NSWindow.Level.floating.rawValue
        func row(id: CGWindowID, layer: Int) -> [String: Any] {
            [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid_t(501),
             kCGWindowLayer as String: layer, kCGWindowBounds as String: floatingBounds.dictionaryRepresentation]
        }
        let policy = OwnWindowCapturePolicy(processID: 501, ordinaryWindowIDs: [70])
        let rows = [row(id: 71, layer: NSWindow.Level.popUpMenu.rawValue), row(id: 70, layer: floatingLayer)]
        func pick(_ screen: CGRect, point: CGPoint) -> CapturableWindow? {
            let windows = WindowInspector.capturableWindows(
                from: rows, screenFrame: screen, primaryDisplayHeight: primary.height, policy: policy
            )
            return WindowInspector.window(at: point, in: windows)
        }
        XCTAssertTrue(OwnWindowCapturePolicy.isOrdinary(explicitlyExcluded: false, collectionBehavior: [],
            styleMask: [.titled], level: .floating, isSheet: false))
        let mainPart = try XCTUnwrap(pick(primary, point: CGPoint(x: 1890, y: 75)))
        let portraitPart = try XCTUnwrap(pick(portrait, point: CGPoint(x: 60, y: 420)))
        XCTAssertEqual(mainPart.windowID, 70)
        XCTAssertEqual(portraitPart.windowID, 70)
        XCTAssertEqual(mainPart.frameInDisplay, CGRect(x: 1850, y: 30, width: 70, height: 120))
        XCTAssertEqual(portraitPart.frameInDisplay, CGRect(x: 0, y: 390, width: 180, height: 120))
        XCTAssertEqual(DisplayGeometry.localRectToPixelRect(
            portraitPart.frameInDisplay, displaySize: portrait.size, imagePixelSize: CGSize(width: 1800, height: 2880)
        ), CGRect(x: 0, y: 780, width: 360, height: 240))
    }

    func testWatchdogUnlocksWhileOldOperationWaitsAndIgnoresItsLateReply() async throws {
        let startup = CaptureStartup<Int>(timeout: .milliseconds(50))
        let old = WaitingCapture()
        var seen: [String] = []
        defer { old.finish(19) }
        try startup.start({ await old.wait() }) { result in
            switch result {
            case .failure(let error):
                if case .timedOut = error as? ScreenCaptureError {
                    seen.append("timeout")
                } else {
                    XCTFail("Unexpected error: \(error)")
                }
            case .success(let value):
                seen.append("stale \(value)")
            }
        }

        try await until { old.isWaiting }
        try await until { seen == ["timeout"] }
        XCTAssertFalse(startup.isStarting)
        XCTAssertTrue(old.isWaiting)
        try startup.start({ 7 }) { result in
            if let value = try? result.get() { seen.append("new \(value)") }
        }
        try await until { seen == ["timeout", "new 7"] }
        old.finish(19)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(seen, ["timeout", "new 7"])
    }

    func testRepeatedCancellationBoundsUncooperativeRequests() async throws {
        let startup = CaptureStartup<Int>(timeout: .seconds(5), maxOutstanding: 2)
        let first = WaitingCapture()
        let second = WaitingCapture()
        defer {
            first.finish(1)
            second.finish(2)
        }
        try startup.start({ await first.wait() }) { _ in XCTFail("Cancelled request completed") }
        try await until { first.isWaiting }
        startup.cancel()
        XCTAssertFalse(startup.isStarting)
        try startup.start({ await second.wait() }) { _ in XCTFail("Cancelled request completed") }
        try await until { second.isWaiting }
        startup.cancel()
        XCTAssertThrowsError(try startup.start({ 3 }) { _ in XCTFail("No slot available") }) { error in
            guard case .previousRequestsStillFinishing = error as? ScreenCaptureError else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        first.finish(1)
        second.finish(2)

        var fresh: Int?
        var startedFresh = false
        try await until {
            if startedFresh { return fresh == 3 }
            do {
                try startup.start({ 3 }) { result in fresh = try? result.get() }
                startedFresh = true
            } catch { }
            return false
        }
        XCTAssertEqual(fresh, 3)
    }

    func testCrossDisplayDragClipsEndpointWithoutSlidingTheSelectionAnchor() {
        let display = CGSize(width: 1920, height: 1080)
        let right = DisplayGeometry.anchoredDragRect(
            from: CGPoint(x: 1800, y: 300), to: CGPoint(x: 2000, y: 440), in: display
        )
        XCTAssertEqual(right, CGRect(x: 1800, y: 300, width: 120, height: 140))
        XCTAssertEqual(DisplayGeometry.localRectToPixelRect(
            right, displaySize: display, imagePixelSize: CGSize(width: 3840, height: 2160)
        ), CGRect(x: 3600, y: 600, width: 240, height: 280))
        let corner = DisplayGeometry.anchoredDragRect(
            from: CGPoint(x: 1870, y: 1030), to: CGPoint(x: 1950, y: 1150), in: display
        )
        XCTAssertEqual(corner, CGRect(x: 1870, y: 1030, width: 50, height: 50))
        let left = DisplayGeometry.anchoredDragRect(
            from: CGPoint(x: 120, y: 300), to: CGPoint(x: -55, y: 440), in: display
        )
        XCTAssertEqual(left, CGRect(x: 0, y: 300, width: 120, height: 140))
    }

    func testOwnWindowClassificationIncludesOrdinaryContentButNotTransientChrome() {
        XCTAssertTrue(OwnWindowCapturePolicy.isOrdinary(explicitlyExcluded: false, collectionBehavior: [],
                                                         styleMask: [.titled], level: .normal, isSheet: false))
        XCTAssertTrue(OwnWindowCapturePolicy.isOrdinary(explicitlyExcluded: false, collectionBehavior: [],
                                                         styleMask: [.borderless], level: .normal, isSheet: false))
        XCTAssertTrue(OwnWindowCapturePolicy.isOrdinary(explicitlyExcluded: false, collectionBehavior: [.transient],
                                                         styleMask: [.borderless], level: .modalPanel, isSheet: true))
        XCTAssertFalse(OwnWindowCapturePolicy.isOrdinary(explicitlyExcluded: true, collectionBehavior: [.transient],
                                                          styleMask: [.borderless], level: .modalPanel, isSheet: true))
        XCTAssertFalse(OwnWindowCapturePolicy.isOrdinary(explicitlyExcluded: true, collectionBehavior: [],
                                                          styleMask: [.titled], level: .normal, isSheet: false))
        XCTAssertFalse(OwnWindowCapturePolicy.isOrdinary(explicitlyExcluded: false, collectionBehavior: [.transient],
                                                          styleMask: [.titled], level: .normal, isSheet: false))
        XCTAssertFalse(OwnWindowCapturePolicy.isOrdinary(explicitlyExcluded: false, collectionBehavior: [],
                                                          styleMask: [.nonactivatingPanel], level: .normal, isSheet: false))
        XCTAssertFalse(OwnWindowCapturePolicy.isOrdinary(explicitlyExcluded: false, collectionBehavior: [],
                                                          styleMask: [.borderless], level: .popUpMenu, isSheet: false))
    }

    func testAppExclusionRecoversOwnTokenFromCatalogWindow() {
        let policy = OwnWindowCapturePolicy(processID: 501, ordinaryWindowIDs: [10, 14])
        XCTAssertEqual(policy.ownApplication(in: [502], windowOwners: [501], processIDOf: { $0 }), 501)
        XCTAssertNil(policy.ownApplication(in: [502], windowOwners: [502], processIDOf: { $0 }))
        XCTAssertEqual(policy.restrictingToCatalog([10]).ordinaryWindowIDs, [10])
    }

    func testFrozenOrdinaryWindowsSnapAndSurviveAcrossDisplays() async throws {
        let first = CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 96, height: 96), scale: 1)
        let second = CaptureDisplay(id: 2, frame: CGRect(x: 96, y: 0, width: 96, height: 96), scale: 1)
        let settingsID: CGWindowID = 10
        let overlayID: CGWindowID = 11
        let otherID: CGWindowID = 12
        let toastID: CGWindowID = 13
        let ocrID: CGWindowID = 14
        let lateID: CGWindowID = 15
        let ownPID: pid_t = 501
        let otherPID: pid_t = 502
        let policy = OwnWindowCapturePolicy(processID: ownPID, ordinaryWindowIDs: [settingsID, ocrID, lateID])
            .restrictingToCatalog([settingsID, ocrID, overlayID, toastID])
        let firstOwn = CGRect(x: 8, y: 8, width: 32, height: 32)
        let secondOwn = firstOwn.offsetBy(dx: 96, dy: 0)
        let external = CGRect(x: 56, y: 48, width: 32, height: 32)
        let layers = [
            (overlayID, ownPID, firstOwn), (settingsID, ownPID, firstOwn), (otherID, otherPID, external),
            (toastID, ownPID, secondOwn), (ocrID, ownPID, secondOwn), (otherID + 30, otherPID, external.offsetBy(dx: 96, dy: 0)),
        ]
        let rows = layers.map { id, pid, rect in
            [kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid,
             kCGWindowLayer as String: 0, kCGWindowBounds as String: rect.dictionaryRepresentation] as [String: Any]
        }
        let adapter = ScreenCaptureAdapter(
            layout: { CaptureDisplayLayout(generation: 0, displays: [first, second]) },
            hasAccess: { true },
            imageSource: {
                // The late app window is not in the catalog; app-wide exclusion still prevents it leaking.
                let liveLayers = [(lateID, ownPID, secondOwn)] + layers
                return CaptureImageSource(
                    displayIDs: [first.id, second.id],
                    windows: { target, _ in
                        WindowInspector.capturableWindows(
                            from: rows, screenFrame: target.frame, primaryDisplayHeight: 96, policy: policy
                        )
                    },
                    capture: { target in
                        let context = try XCTUnwrap(CGContext(
                            data: nil, width: 96, height: 96, bitsPerComponent: 8, bytesPerRow: 96 * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                        ))
                        for (id, pid, rect) in liveLayers.reversed() where rect.intersects(target.frame) {
                            guard pid != ownPID || policy.includesOwnWindow(id, ownerPID: pid) else { continue }
                            context.setFillColor(red: [overlayID, toastID, lateID].contains(id) ? 1 : 0,
                                                 green: pid == ownPID ? 1 : 0,
                                                 blue: pid == otherPID ? 1 : 0, alpha: 1)
                            context.fill(CGRect(x: rect.minX - target.frame.minX, y: 96 - rect.maxY,
                                                width: rect.width, height: rect.height))
                        }
                        return try XCTUnwrap(context.makeImage())
                    }
                )
            }
        )
        let request = try ScreenCapturer.prepare(point: nil, using: adapter)
        let result = try await ScreenCapturer.capture(request, using: adapter)
        XCTAssertEqual(result.snapshots.count, 2)
        for (snap, expectedOwn, expectedOther) in zip(result.snapshots, [(settingsID, otherID), (ocrID, otherID + 30)])
            .map({ ($0.0, $0.1.0, $0.1.1) }) {
            XCTAssertEqual(snap.windows.map(\.windowID), [expectedOwn, expectedOther])
            XCTAssertEqual(WindowInspector.window(at: CGPoint(x: 20, y: 20), in: snap.windows)?.windowID, expectedOwn)
            XCTAssertEqual(WindowInspector.window(at: CGPoint(x: 60, y: 60), in: snap.windows)?.windowID, expectedOther)
            func pixel(_ rect: CGRect) throws -> [UInt8] {
                let crop = try XCTUnwrap(snap.cgImage.cropping(to: rect))
                return Array((try XCTUnwrap(crop.dataProvider?.data) as Data).prefix(4))
            }
            XCTAssertEqual(try pixel(firstOwn.insetBy(dx: 4, dy: 4)), [0, 255, 0, 255])
            XCTAssertEqual(try pixel(external.insetBy(dx: 4, dy: 4)), [0, 0, 255, 255])
        }
    }

    private func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition(), "Timed out waiting for the fixture")
    }
}

@MainActor
private final class FakeCapture {
    var generation: UInt64 = 0
    var displays = [
        CaptureDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), scale: 2),
        CaptureDisplay(id: 2, frame: CGRect(x: 1920, y: 0, width: 1920, height: 1080), scale: 1),
    ]
    var permissionGranted = true
    var available: Set<CGDirectDisplayID> = [1, 2]
    var attempts: [CGDirectDisplayID] = []
    var catalogCalls = 0
    var fault: (CGDirectDisplayID) throws -> Void = { _ in }

    var adapter: ScreenCaptureAdapter {
        ScreenCaptureAdapter(
            layout: { CaptureDisplayLayout(generation: self.generation, displays: self.displays) },
            hasAccess: { self.permissionGranted },
            imageSource: {
                self.catalogCalls += 1
                return CaptureImageSource(displayIDs: self.available, windows: { _, _ in [] }) { display in
                    self.attempts.append(display.id)
                    try self.fault(display.id)
                    let context = CGContext(
                        data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    )!
                    return context.makeImage()!
                }
            }
        )
    }
}

@MainActor
private final class WaitingCapture {
    private var reply: CheckedContinuation<Int, Never>?
    var isWaiting: Bool { reply != nil }

    func wait() async -> Int {
        await withCheckedContinuation { reply = $0 }
    }

    func finish(_ value: Int) {
        let waiting = reply
        reply = nil
        waiting?.resume(returning: value)
    }
}


final class CaptureOverlayRecoveryTests: XCTestCase {
    private func display(_ id: UInt32, x: CGFloat = 0, scale: CGFloat = 2) -> CaptureDisplay {
        CaptureDisplay(id: id, frame: CGRect(x: x, y: 0, width: 1200, height: 800), scale: scale)
    }

    func testUncommittedSelectionNeedsFreshPixelsAfterWake() {
        let screens = [display(1)]
        XCTAssertEqual(CaptureOverlayRecovery.evaluate(captured: screens, editingID: nil, current: screens), .retake)
    }

    func testRetainsEditorWhileDroppingOnlyStaleSibling() {
        let active = display(1), sibling = display(2, x: 1200)
        XCTAssertEqual(CaptureOverlayRecovery.evaluate(
            captured: [active, sibling], editingID: 1, current: [active, display(2, x: -1200)]
        ), .keepEditor(dropping: [2]))
    }

    func testMissingMovedOrRescaledEditorCannotExportStaleSnapshot() {
        let active = display(1), sibling = display(2, x: 1200)
        for screens in [[sibling], [display(1, x: -1200), sibling], [display(1, scale: 1), sibling]] {
            XCTAssertEqual(CaptureOverlayRecovery.evaluate(captured: [active, sibling], editingID: 1, current: screens), .retake)
        }
    }
}
