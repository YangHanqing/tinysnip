import AppKit
import CoreGraphics

struct CapturableWindow: Sendable, Equatable {
    let windowID: CGWindowID
    /// Frame in the target display's flipped local coordinates (top-left origin).
    let frameInDisplay: CGRect
    let ownerPID: pid_t
    let title: String
}

/// Mark application-owned capture chrome and short-lived overlays explicitly.
/// Ordinary settings, OCR result, and future content windows need no marker.
protocol CaptureExcludedWindow: AnyObject {}

struct OwnWindowCapturePolicy {
    let processID: pid_t
    let ordinaryWindowIDs: Set<CGWindowID>

    static func isOrdinary(
        explicitlyExcluded: Bool, collectionBehavior: NSWindow.CollectionBehavior,
        styleMask: NSWindow.StyleMask, level: NSWindow.Level, isSheet: Bool
    ) -> Bool {
        guard !explicitlyExcluded else { return false }
        if isSheet { return true }
        guard !collectionBehavior.contains(.transient) else { return false }
        // Cocoa menus, combo-box dropdowns and status/tooltip windows are
        // auxiliary surfaces, not document content. A titled floating panel
        // or a modal content window can still be useful to capture.
        if level == .normal {
            return !styleMask.contains(.nonactivatingPanel) || styleMask.contains(.titled)
        }
        return level.rawValue <= NSWindow.Level.modalPanel.rawValue && styleMask.contains(.titled)
    }

    @MainActor
    static func current() -> Self {
        let ids = NSApp?.windows.compactMap { window -> CGWindowID? in
            guard window.isVisible, !window.isMiniaturized,
                  isOrdinary(explicitlyExcluded: window is CaptureExcludedWindow,
                             collectionBehavior: window.collectionBehavior, styleMask: window.styleMask,
                             level: window.level, isSheet: window.isSheet) else { return nil }
            return CGWindowID(exactly: window.windowNumber)
        } ?? []
        return Self(processID: ProcessInfo.processInfo.processIdentifier, ordinaryWindowIDs: Set(ids))
    }

    func ownApplication<Application>(
        in applications: [Application], windowOwners: [Application],
        processIDOf: (Application) -> pid_t
    ) -> Application? {
        applications.first { processIDOf($0) == processID }
            ?? windowOwners.first { processIDOf($0) == processID }
    }

    /// Freeze the same exception IDs for the pixel filter and pointer hit test.
    func restrictingToCatalog(_ windowIDs: Set<CGWindowID>) -> Self {
        Self(processID: processID, ordinaryWindowIDs: ordinaryWindowIDs.intersection(windowIDs))
    }

    func includesOwnWindow(_ windowID: CGWindowID, ownerPID: pid_t?) -> Bool {
        ownerPID == processID && ordinaryWindowIDs.contains(windowID)
    }

    func excludesOwnTransient(_ windowID: CGWindowID, ownerPID: pid_t?) -> Bool {
        ownerPID == processID && !includesOwnWindow(windowID, ownerPID: ownerPID)
    }
}

enum WindowInspector {
    /// Snapshot visible window metadata once, before any display image is taken.
    static func onScreenWindowList() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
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
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  layer == 0 || policy.includesOwnWindow(windowID, ownerPID: pid),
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
