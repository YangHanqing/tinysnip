import AppKit
import CoreGraphics

struct CapturableWindow: Sendable, Equatable {
    let windowID: CGWindowID
    /// Frame in the target display's flipped local coordinates (top-left origin).
    let frameInDisplay: CGRect
    let ownerPID: pid_t
    let title: String
}

struct OwnWindowCapturePolicy {
    let processID: pid_t
    let settingsWindowIDs: Set<CGWindowID>

    @MainActor
    static func current() -> Self {
        let ids = NSApp?.windows.compactMap { window -> CGWindowID? in
            guard window is SettingsWindow, window.isVisible, !window.isMiniaturized,
                  window.level == .normal else { return nil }
            return CGWindowID(exactly: window.windowNumber)
        } ?? []
        return Self(processID: ProcessInfo.processInfo.processIdentifier, settingsWindowIDs: Set(ids))
    }

    func includesSettingsWindow(_ windowID: CGWindowID, ownerPID: pid_t?) -> Bool {
        ownerPID == processID && settingsWindowIDs.contains(windowID)
    }

    func excludesOwnTransient(_ windowID: CGWindowID, ownerPID: pid_t?) -> Bool {
        ownerPID == processID && !includesSettingsWindow(windowID, ownerPID: ownerPID)
    }
}

enum WindowInspector {
    /// Returns visible standard windows intersecting `screenFrame`, ordered front-to-back.
    static func windowsOnScreen(
        screenFrame: CGRect,
        primaryDisplayHeight: CGFloat,
        policy: OwnWindowCapturePolicy
    ) -> [CapturableWindow] {
        guard let rawList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        return capturableWindows(
            from: rawList, screenFrame: screenFrame, primaryDisplayHeight: primaryDisplayHeight, policy: policy
        )
    }

    static func capturableWindows(
        from rawList: [[String: Any]], screenFrame: CGRect, primaryDisplayHeight: CGFloat,
        policy: OwnWindowCapturePolicy
    ) -> [CapturableWindow] {
        var result: [CapturableWindow] = []
        for entry in rawList {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let windowID = entry[kCGWindowNumber as String] as? CGWindowID,
                  !policy.excludesOwnTransient(windowID, ownerPID: pid),
                  let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let cgBounds = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }

            if let alpha = entry[kCGWindowAlpha as String] as? Double, alpha <= 0.01 {
                continue
            }

            let appKitBounds = DisplayGeometry.cgGlobalToAppKit(cgBounds, primaryDisplayHeight: primaryDisplayHeight)
            let clippedAppKit = appKitBounds.intersection(screenFrame)
            guard !clippedAppKit.isNull, clippedAppKit.width >= 24, clippedAppKit.height >= 24 else {
                continue
            }

            let localRect = DisplayGeometry.appKitToFlippedLocal(clippedAppKit, screenFrame: screenFrame)
            let title = (entry[kCGWindowName as String] as? String)
                ?? (entry[kCGWindowOwnerName as String] as? String)
                ?? ""

            result.append(CapturableWindow(
                windowID: windowID,
                frameInDisplay: localRect,
                ownerPID: pid,
                title: title
            ))
        }
        return result
    }

    static func window(at localPoint: CGPoint, in windows: [CapturableWindow]) -> CapturableWindow? {
        windows.first { $0.frameInDisplay.contains(localPoint) }
    }
}
