import AppKit
import Carbon.HIToolbox
import Combine
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Bindable private var settings: AppSettings
    @State private var loginStatus = LoginItem.status
    @State private var hasScreenPermission = ScreenCapturePermission.hasAccess
    @State private var explainingPermission = false
    private let refresh = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init(settings: AppSettings = .shared) {
        self.settings = settings
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("通用") {
                    Picker("外观", selection: $settings.appearance) {
                        ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("显示菜单栏图标", isOn: $settings.showMenuBarIcon)
                    if !settings.showMenuBarIcon {
                        note("从应用启动器、Spotlight 或“应用程序”打开 TinySnip 即可进入设置，重新显示图标。截图快捷键仍然可用。")
                    }
                    Toggle("登录时启动", isOn: Binding(
                        get: { loginStatus == .enabled || loginStatus == .requiresApproval },
                        set: { LoginItem.set($0); loginStatus = LoginItem.status }
                    ))
                    if loginStatus == .requiresApproval {
                        note("需要在“系统设置 ▸ 通用 ▸ 登录项”中允许 TinySnip。")
                    }
                }

                Section("截图与权限") {
                    HStack {
                        Text("截取区域或窗口")
                        Spacer()
                        ShortcutRecorder(shortcut: $settings.shortcut)
                    }
                    HStack {
                        Text("屏幕录制权限")
                        Button { explainingPermission.toggle() } label: {
                            Image(systemName: "info.circle").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("为什么需要屏幕录制权限")
                        .popover(isPresented: $explainingPermission) {
                            Text("TinySnip 需要“屏幕录制”权限来截取所选窗口或屏幕区域。所有截图、标注、打码和文字识别均在本机完成。\n\n可在“系统设置 ▸ 隐私与安全性 ▸ 屏幕录制”中管理此授权。")
                                .font(.system(size: 13))
                                .padding(16)
                                .frame(width: 320)
                        }
                        Spacer()
                        if hasScreenPermission {
                            Label("已授权", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            Button("前往授权") {
                                _ = ScreenCapturePermission.requestAccess()
                                ScreenCapturePermission.openSystemSettings()
                            }
                        }
                    }
                    note("首次截图时系统会询问屏幕录制权限。若系统提示需要重新打开应用，请重启 TinySnip。")
                }

                Section("更新") {
                    HStack {
                        Toggle("自动检查更新", isOn: $settings.checkForUpdates)
                        Spacer()
                        Button("立即检查") { UpdateChecker.shared.checkNow() }
                    }
                    if let release = UpdateChecker.shared.available {
                        LabeledContent("TinySnip \(release.versionString) 已发布") {
                            Button("下载") { UpdateChecker.shared.openAvailable() }
                        }
                    }
                    note("每 30 天向 GitHub 查询一次最新版本，只打开发布页面，不会自动下载或安装。")
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Text("截图与文字识别仅在本机处理")
                Spacer()
                HStack(spacing: 8) {
                    Text("版本 \(version)")
                    Text("·")
                    Link("GitHub", destination: URL(string: "https://github.com/YangHanqing/tinysnip")!)
                    Text("·")
                    Link("反馈问题", destination: URL(string: "https://github.com/YangHanqing/tinysnip/issues/new")!)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
        }
        .frame(width: 560, height: 530)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(settings.appearance.colorScheme)
        .onChange(of: settings.appearance) { NSApp.appearance = settings.appearance.nsAppearance }
        .onReceive(refresh) { _ in
            hasScreenPermission = ScreenCapturePermission.hasAccess
            loginStatus = LoginItem.status
        }
        .onAppear {
            UpdateChecker.shared.checkIfDue()
        }
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Click, then press the new combination. Needs ⌘, ⌥ or ⌃ (or a function key); Escape cancels.
struct ShortcutRecorder: View {
    @Binding var shortcut: Shortcut
    @State private var recording = false
    @State private var monitor: Any?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                Button {
                    recording ? stop() : start()
                } label: {
                    Group {
                        if recording {
                            Text("请按下快捷键…")
                        } else {
                            Text(shortcut.display)
                        }
                    }
                        .frame(minWidth: 76)
                }
                if shortcut != .standard, !recording {
                    Button("恢复默认") { apply(.standard) }
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            } else if let conflict = HotKeyCenter.shared.conflict, conflict == shortcut, !recording {
                Text("\(conflict.display) 已被其他应用占用。请换一个快捷键，或退出那个应用。")
                    .font(.caption).foregroundStyle(.red)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 260, alignment: .trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .onDisappear { stop() }
    }

    private func start() {
        error = nil
        recording = true
        HotKeyCenter.shared.pause()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let keyCode = event.keyCode
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            MainActor.assumeIsolated {
                if Int(keyCode) == kVK_Escape {
                    stop()
                } else if flags.intersection([.command, .option, .control]).isEmpty && !KeyNames.isFunctionKey(keyCode) {
                    NSSound.beep()
                } else {
                    let new = Shortcut(
                        keyCode: UInt32(keyCode),
                        modifiers: KeyNames.carbonModifiers(flags),
                        keyLabel: KeyNames.label(for: keyCode)
                    )
                    if KeyNames.isReservedByEveryApp(keyCode: keyCode, modifiers: new.modifiers) {
                        error = String(localized: "\(new.display) 是所有应用都在用的快捷键，请换一个")
                        stop()
                    } else {
                        apply(new)
                    }
                }
            }
            return nil
        }
    }

    private func apply(_ new: Shortcut) {
        if HotKeyCenter.shared.register(new) {
            shortcut = new
            error = nil
        } else {
            error = String(localized: "\(new.display) 已被系统或其他应用占用，请换一个")
        }
        stop()
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { HotKeyCenter.shared.registerKeepingRetry(shortcut) }
        recording = false
    }
}
