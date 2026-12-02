import AppKit
import SwiftUI

@main
struct TinySnipApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var settings = AppSettings.shared

    var body: some Scene {
        @Bindable var settings = settings
        MenuBarExtra("TinySnip", systemImage: "crop", isInserted: $settings.showMenuBarIcon) {
            MenuContent()
        }
    }
}

private struct MenuContent: View {
    private let settings = AppSettings.shared

    var body: some View {
        Button("截取区域或窗口（\(settings.shortcut.display)）") {
            CaptureCoordinator.shared.startInteractiveCapture()
        }
        Button("截取当前屏幕") {
            CaptureCoordinator.shared.startCurrentScreenCapture()
        }
        if let release = UpdateChecker.shared.available {
            Button("下载新版本 \(release.versionString)…") {
                UpdateChecker.shared.openAvailable()
            }
        }
        if let conflict = HotKeyCenter.shared.conflict {
            Button("⚠︎ 快捷键 \(conflict.display) 被其他应用占用…") {
                AppDelegate.openSettings(.capture)
            }
        }
        if !ScreenCapturePermission.hasAccess {
            Button("⚠︎ 需要屏幕录制权限…") {
                PermissionGuide.present {
                    CaptureCoordinator.shared.startInteractiveCapture()
                }
            }
        }
        Divider()
        Button("设置…") { AppDelegate.openSettings() }
            .keyboardShortcut(",")
        Button("检查更新…") { UpdateChecker.shared.checkNow() }
        Button("反馈问题…") {
            if let url = URL(string: "https://github.com/YangHanqing/tinysnip/issues/new") {
                NSWorkspace.shared.open(url)
            }
        }
        Divider()
        Button("退出 TinySnip") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) static weak var shared: AppDelegate?
    private var settingsWindow: SettingsWindow?
    private var settingsCloseObserver: NSObjectProtocol?
    private var termSource: DispatchSourceSignal?
    private var instanceLock: SingleInstanceLock?

    static var isTesting: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        guard !Self.isTesting else { return }

        do {
            instanceLock = try SingleInstanceLock.acquire()
        } catch {
            NSLog("TinySnip: could not acquire the single-instance lock: %@", error.localizedDescription)
        }
        guard instanceLock != nil else {
            NSApp.terminate(nil)
            return
        }

        NSApp.appearance = AppSettings.shared.appearance.nsAppearance
        HotKeyCenter.shared.action = {
            CaptureCoordinator.shared.startInteractiveCapture()
        }
        if !HotKeyCenter.shared.registerKeepingRetry(AppSettings.shared.shortcut) {
            showSettings(.capture)
        }
        if !AppSettings.shared.showMenuBarIcon {
            showSettings(nil)
        }

        LoginItem.applyDefaultOnce()
        UpdateChecker.shared.scheduleLaunchCheck()

        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { NSApp.terminate(nil) }
        source.resume()
        termSource = source
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard instanceLock != nil else { return false }
        Self.openSettings()
        return false
    }

    static func openSettings(_ page: SettingsPage? = nil) {
        shared?.showSettings(page)
    }

    private func showSettings(_ page: SettingsPage?) {
        if settingsWindow == nil {
            let window = SettingsWindow(page: page ?? .general)
            settingsWindow = window

            settingsCloseObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let observer = self.settingsCloseObserver {
                        NotificationCenter.default.removeObserver(observer)
                    }
                    self.settingsCloseObserver = nil
                    self.settingsWindow = nil
                }
            }
        }
        if let page {
            settingsWindow?.select(page)
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
