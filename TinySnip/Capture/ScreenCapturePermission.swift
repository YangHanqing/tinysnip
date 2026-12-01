import AppKit

enum ScreenCapturePermission {
    static var hasAccess: Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    static func requestAccess() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

@MainActor
enum PermissionGuide {
    /// Explains how to grant Screen Recording permission and lets the user retry or open System Settings.
    static func present(onRetry: @escaping @MainActor () -> Void) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = String(localized: "需要“屏幕录制”权限")
        alert.informativeText = String(localized: "TinySnip 需要屏幕录制权限来截取窗口或屏幕区域，所有截图与文字识别均在本机完成。\n\n请在“系统设置 ▸ 隐私与安全性 ▸ 屏幕录制”中打开 TinySnip 的开关。如系统提示需要重新打开应用，请退出后重新启动 TinySnip。")
        alert.alertStyle = .informational
        alert.addButton(withTitle: String(localized: "打开系统设置"))
        alert.addButton(withTitle: String(localized: "重新尝试截图"))
        alert.addButton(withTitle: String(localized: "取消"))
        alert.buttons[2].keyEquivalent = "\u{1b}"

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            ScreenCapturePermission.openSystemSettings()
        case .alertSecondButtonReturn:
            onRetry()
        default:
            break
        }
    }
}
