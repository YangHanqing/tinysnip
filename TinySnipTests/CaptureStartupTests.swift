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

    func testOwnSettingsCanSnapAndSurviveDisplayPixelCapture() async throws {
        let screen = CGRect(x: 0, y: 0, width: 96, height: 96)
        let display = CaptureDisplay(id: 1, frame: screen, scale: 1)
        let settingsID: CGWindowID = 10
        let transientID: CGWindowID = 11
        let otherID: CGWindowID = 12
        let ownPID: pid_t = 501
        let otherPID: pid_t = 502
        let policy = OwnWindowCapturePolicy(processID: ownPID, settingsWindowIDs: [settingsID])
        let settingsRect = CGRect(x: 8, y: 8, width: 32, height: 32)
        let transientRect = settingsRect
        let otherRect = CGRect(x: 56, y: 48, width: 32, height: 32)
        let layers = [(transientID, ownPID, transientRect), (settingsID, ownPID, settingsRect), (otherID, otherPID, otherRect)]
        let rows = layers.map { id, pid, rect in
            [
                kCGWindowNumber as String: id, kCGWindowOwnerPID as String: pid,
                kCGWindowLayer as String: 0, kCGWindowBounds as String: rect.dictionaryRepresentation
            ] as [String: Any]
        }
        let adapter = ScreenCaptureAdapter(
            layout: { CaptureDisplayLayout(generation: 0, displays: [display]) },
            hasAccess: { true },
            windows: { _, _ in
                WindowInspector.capturableWindows(
                    from: rows, screenFrame: screen, primaryDisplayHeight: screen.height, policy: policy
                )
            },
            imageSource: {
                // Simulate the ScreenCaptureKit app exclusions/exceptions without accessing the display.
                let keep = layers.reversed().filter { id, pid, _ in
                    pid != ownPID || policy.includesSettingsWindow(id, ownerPID: pid)
                }
                let context = try XCTUnwrap(CGContext(
                    data: nil, width: 96, height: 96, bitsPerComponent: 8, bytesPerRow: 96 * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                for (id, _, rect) in keep {
                    context.setFillColor(red: id == transientID ? 1 : 0, green: id == settingsID ? 1 : 0,
                                         blue: id == otherID ? 1 : 0, alpha: 1)
                    context.fill(CGRect(x: rect.minX, y: screen.height - rect.maxY, width: rect.width, height: rect.height))
                }
                let image = try XCTUnwrap(context.makeImage())
                return CaptureImageSource(displayIDs: [display.id], capture: { _ in image })
            }
        )
        let request = try ScreenCapturer.prepare(point: nil, using: adapter)
        let result = try await ScreenCapturer.capture(request, using: adapter)
        let snapshot = try XCTUnwrap(result.snapshots.first)
        XCTAssertEqual(snapshot.windows.map(\.windowID), [settingsID, otherID])
        XCTAssertEqual(WindowInspector.window(at: CGPoint(x: 20, y: 20), in: snapshot.windows)?.windowID, settingsID)
        XCTAssertEqual(WindowInspector.window(at: CGPoint(x: 60, y: 60), in: snapshot.windows)?.windowID, otherID)

        let crop = try XCTUnwrap(snapshot.cgImage.cropping(to: settingsRect.insetBy(dx: 4, dy: 4)))
        let pixels = try XCTUnwrap(crop.dataProvider?.data) as Data
        XCTAssertEqual(Array(pixels.prefix(4)), [0, 255, 0, 255], "settings pixels must survive, not the red transient")
        XCTAssertTrue(policy.excludesOwnTransient(transientID, ownerPID: ownPID))
        XCTAssertFalse(policy.excludesOwnTransient(otherID, ownerPID: otherPID))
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
            windows: { _, _ in [] },
            imageSource: {
                self.catalogCalls += 1
                return CaptureImageSource(displayIDs: self.available) { display in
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
