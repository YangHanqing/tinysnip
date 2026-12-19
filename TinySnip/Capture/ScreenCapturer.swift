import AppKit
import ScreenCaptureKit

struct DisplaySnapshot: Sendable {
    let displayID: CGDirectDisplayID
    let screenFrame: CGRect
    let backingScaleFactor: CGFloat
    let cgImage: CGImage
    let windows: [CapturableWindow]

    var displaySize: CGSize { screenFrame.size }
    var pixelSize: CGSize { CGSize(width: cgImage.width, height: cgImage.height) }
}

enum ScreenCaptureError: LocalizedError {
    case permissionDenied
    case displayNotFound
    case displayLayoutChanged
    case timedOut
    case previousRequestsStillFinishing
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            String(localized: "未获得屏幕录制权限。")
        case .displayNotFound:
            String(localized: "未找到可用的显示器。")
        case .displayLayoutChanged:
            String(localized: "显示器布局已变化，请重新截图。")
        case .timedOut:
            String(localized: "等待系统截图超时，可以重试。")
        case .previousRequestsStillFinishing:
            String(localized: "系统仍在处理此前的截图。请稍后重试；若一直无响应，请重新打开 TinySnip。")
        case .captureFailed(let detail):
            String(localized: "屏幕截取失败：\(detail)")
        }
    }
}

struct CaptureDisplay: Equatable {
    let id: CGDirectDisplayID
    let frame: CGRect
    let scale: CGFloat
}

struct CaptureDisplayLayout: Equatable {
    let generation: UInt64
    let displays: [CaptureDisplay]
}

struct CaptureScreenRequest {
    let layout: CaptureDisplayLayout
    let targets: [CaptureDisplay]
}

struct DisplayCaptureResult {
    let snapshots: [DisplaySnapshot]
    let missedDisplayCount: Int
}

/// Isolates the system APIs from the capture policy so failure order and display
/// changes can be tested without reading the screen or requesting permission.
struct ScreenCaptureAdapter {
    let layout: @MainActor () -> CaptureDisplayLayout
    let hasAccess: @MainActor () -> Bool
    let imageSource: @MainActor () async throws -> CaptureImageSource
}

struct CaptureImageSource {
    let displayIDs: Set<CGDirectDisplayID>
    let windows: @MainActor (CaptureDisplay, CaptureDisplayLayout) -> [CapturableWindow]
    let capture: @MainActor (CaptureDisplay) async throws -> CGImage
}

@MainActor
enum ScreenCapturer {
    static let system = SystemScreenCaptureAdapter().adapter

    /// Resolve the display ID from the trigger point before any suspension.
    /// A missing target is an error, not an invitation to capture another screen.
    static func prepare(
        point: CGPoint?,
        using adapter: ScreenCaptureAdapter
    ) throws -> CaptureScreenRequest {
        let layout = adapter.layout()
        let targets: [CaptureDisplay]
        if let point {
            guard let target = layout.displays.first(where: { $0.frame.contains(point) }) else {
                throw ScreenCaptureError.displayNotFound
            }
            targets = [target]
        } else {
            targets = layout.displays
        }
        guard !targets.isEmpty else { throw ScreenCaptureError.displayNotFound }
        return CaptureScreenRequest(layout: layout, targets: targets)
    }

    static func capture(
        _ request: CaptureScreenRequest,
        using adapter: ScreenCaptureAdapter
    ) async throws -> DisplayCaptureResult {
        func checkCurrent() throws {
            try Task.checkCancellation()
            guard adapter.layout() == request.layout else { throw ScreenCaptureError.displayLayoutChanged }
            guard adapter.hasAccess() else { throw ScreenCaptureError.permissionDenied }
        }

        try checkCurrent()
        let source: CaptureImageSource
        do {
            source = try await adapter.imageSource()
        } catch {
            try Task.checkCancellation()
            let failure = captureError(error, using: adapter)
            if case .permissionDenied = failure { throw failure }
            try checkCurrent()
            throw failure
        }
        try checkCurrent()

        var snapshots: [DisplaySnapshot] = []
        var firstFailure: ScreenCaptureError?
        for target in request.targets {
            try checkCurrent()
            guard source.displayIDs.contains(target.id) else {
                firstFailure = firstFailure ?? .displayNotFound
                continue
            }
            let windows = source.windows(target, request.layout)
            let image: CGImage
            do {
                image = try await source.capture(target)
            } catch {
                try Task.checkCancellation()
                let failure = captureError(error, using: adapter)
                if case .permissionDenied = failure { throw failure }
                try checkCurrent()
                firstFailure = firstFailure ?? failure
                continue
            }
            try checkCurrent()
            snapshots.append(DisplaySnapshot(
                displayID: target.id,
                screenFrame: target.frame,
                backingScaleFactor: target.scale,
                cgImage: image,
                windows: windows
            ))
        }
        try checkCurrent()
        guard !snapshots.isEmpty else { throw firstFailure ?? .displayNotFound }
        return DisplayCaptureResult(
            snapshots: snapshots,
            missedDisplayCount: request.targets.count - snapshots.count
        )
    }

    private static func captureError(_ error: Error, using adapter: ScreenCaptureAdapter) -> ScreenCaptureError {
        if let error = error as? ScreenCaptureError { return error }
        if (error as? SCStreamError)?.code == .userDeclined || !adapter.hasAccess() {
            return .permissionDenied
        }
        return .captureFailed(error.localizedDescription)
    }
}

@MainActor
private final class SystemScreenCaptureAdapter {
    private var generation: UInt64 = 0

    init() {
        // This adapter lives for the app's lifetime. Both notifications enter
        // on the main queue, along with request creation and validation.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.generation &+= 1 }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.generation &+= 1 }
        }
    }

    var adapter: ScreenCaptureAdapter {
        ScreenCaptureAdapter(
            layout: { self.layout() },
            hasAccess: { ScreenCapturePermission.hasAccess },
            imageSource: {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                let livePolicy = OwnWindowCapturePolicy.current()
                let ownApp = livePolicy.ownApplication(
                    in: content.applications, windowOwners: content.windows.compactMap(\.owningApplication),
                    processIDOf: { $0.processID }
                )
                let ownCatalogWindowIDs = Set(content.windows.compactMap { window in
                    window.owningApplication?.processID == livePolicy.processID ? window.windowID : nil
                })
                let policy = livePolicy.restrictingToCatalog(ownCatalogWindowIDs)
                let ownExceptions = content.windows.filter {
                    policy.includesOwnWindow($0.windowID, ownerPID: $0.owningApplication?.processID)
                }
                let otherApps = content.applications.filter { $0.processID != policy.processID }
                // Do not pass an empty inclusion filter: it must never be
                // interpreted as an unrestricted capture by the system.
                guard ownApp != nil || !otherApps.isEmpty else { throw ScreenCaptureError.displayNotFound }
                let otherPIDs = Set(otherApps.map(\.processID))
                let frozenWindows = WindowInspector.onScreenWindowList().filter { entry in
                    guard ownApp == nil else { return true }
                    guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t else { return false }
                    return otherPIDs.contains(pid)
                }
                let displays = content.displays
                return CaptureImageSource(
                    displayIDs: Set(displays.map(\.displayID)),
                    windows: { target, layout in
                        let primary = layout.displays.first { $0.frame.origin == .zero } ?? layout.displays.first
                        return WindowInspector.capturableWindows(
                            from: frozenWindows, screenFrame: target.frame,
                            primaryDisplayHeight: primary?.frame.height ?? 0, policy: policy
                        )
                    },
                    capture: { target in
                        guard let display = displays.first(where: { $0.displayID == target.id }) else {
                            throw ScreenCaptureError.displayNotFound
                        }
                        // Exclude the whole app + add frozen content exceptions. A toast
                        // created after cataloging still belongs to the excluded app.
                        let filter: SCContentFilter
                        if let ownApp {
                            filter = SCContentFilter(display: display, excludingApplications: [ownApp], exceptingWindows: ownExceptions)
                        } else {
                            // If SCK omits our app token, excluding a window list
                            // would let newly appearing overlays through. Keep
                            // known external apps instead (SCK omits wallpaper and
                            // Dock for this rare fallback).
                            filter = SCContentFilter(display: display, including: otherApps, exceptingWindows: [])
                        }
                        let config = SCStreamConfiguration()
                        config.width = max(1, Int((target.frame.width * target.scale).rounded()))
                        config.height = max(1, Int((target.frame.height * target.scale).rounded()))
                        config.showsCursor = false
                        config.capturesAudio = false
                        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    }
                )
            }
        )
    }

    private func layout() -> CaptureDisplayLayout {
        let specs = NSScreen.screens.compactMap { screen -> CaptureDisplay? in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            return CaptureDisplay(id: number.uint32Value, frame: screen.frame, scale: screen.backingScaleFactor)
        }
        return CaptureDisplayLayout(generation: generation, displays: specs)
    }
}
