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
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            String(localized: "未获得屏幕录制权限。")
        case .displayNotFound:
            String(localized: "未找到可用的显示器。")
        case .captureFailed(let detail):
            String(localized: "屏幕截取失败：\(detail)")
        }
    }
}

enum ScreenCapturer {
    @MainActor
    static func captureAllDisplays() async throws -> [DisplaySnapshot] {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { throw ScreenCaptureError.displayNotFound }
        return try await capture(screens: screens)
    }

    @MainActor
    static func captureDisplay(containing point: CGPoint) async throws -> DisplaySnapshot {
        let screens = NSScreen.screens
        let target = screens.first { $0.frame.contains(point) } ?? NSScreen.main ?? screens.first
        guard let target else { throw ScreenCaptureError.displayNotFound }
        let snapshots = try await capture(screens: [target])
        guard let first = snapshots.first else { throw ScreenCaptureError.displayNotFound }
        return first
    }

    @MainActor
    private static func capture(screens: [NSScreen]) async throws -> [DisplaySnapshot] {
        let primaryHeight = primaryDisplayHeight(from: NSScreen.screens)
        let screenSpecs: [(displayID: CGDirectDisplayID, frame: CGRect, scale: CGFloat, windows: [CapturableWindow])] = screens.compactMap { screen in
            guard let id = screen.displayID else { return nil }
            let windows = WindowInspector.windowsOnScreen(screenFrame: screen.frame, primaryDisplayHeight: primaryHeight)
            return (id, screen.frame, screen.backingScaleFactor, windows)
        }
        guard !screenSpecs.isEmpty else { throw ScreenCaptureError.displayNotFound }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw ScreenCaptureError.captureFailed(error.localizedDescription)
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownApps = content.applications.filter { $0.processID == ownPID }
        let ownWindows = content.windows.filter { $0.owningApplication?.processID == ownPID }

        var snapshots: [DisplaySnapshot] = []
        for spec in screenSpecs {
            guard let scDisplay = content.displays.first(where: { $0.displayID == spec.displayID }) else {
                continue
            }
            let filter: SCContentFilter
            if !ownApps.isEmpty {
                filter = SCContentFilter(display: scDisplay, excludingApplications: ownApps, exceptingWindows: [])
            } else {
                filter = SCContentFilter(display: scDisplay, excludingWindows: ownWindows)
            }

            let config = SCStreamConfiguration()
            config.width = max(1, Int((spec.frame.width * spec.scale).rounded()))
            config.height = max(1, Int((spec.frame.height * spec.scale).rounded()))
            config.showsCursor = false
            config.capturesAudio = false

            do {
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                snapshots.append(DisplaySnapshot(
                    displayID: spec.displayID,
                    screenFrame: spec.frame,
                    backingScaleFactor: spec.scale,
                    cgImage: image,
                    windows: spec.windows
                ))
            } catch {
                throw ScreenCaptureError.captureFailed(error.localizedDescription)
            }
        }
        guard !snapshots.isEmpty else { throw ScreenCaptureError.displayNotFound }
        return snapshots
    }

    private static func primaryDisplayHeight(from screens: [NSScreen]) -> CGFloat {
        if let primary = screens.first(where: { $0.frame.origin == .zero }) {
            return primary.frame.height
        }
        return screens.first?.frame.height ?? 0
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID? {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(number.uint32Value)
    }
}
