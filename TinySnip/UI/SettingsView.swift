import AppKit
import Carbon.HIToolbox
import Combine
import ServiceManagement
import SwiftUI

enum SettingsPage: String, CaseIterable {
    case general, capture, translation, updates

    var title: String {
        switch self {
        case .general: String(localized: "通用")
        case .capture: String(localized: "截图")
        case .translation: String(localized: "翻译")
        case .updates: String(localized: "更新")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .capture: "viewfinder"
        case .translation: "character.bubble"
        case .updates: "arrow.triangle.2.circlepath"
        }
    }

    var contentHeight: CGFloat {
        switch self {
        case .general, .capture: 300
        case .translation: 550
        case .updates: 220
        }
    }

    var toolbarIdentifier: NSToolbarItem.Identifier { .init(rawValue) }
}

@MainActor
@Observable
final class SettingsNavigation {
    var page: SettingsPage

    init(page: SettingsPage) {
        self.page = page
    }
}

final class SettingsWindow: NSWindow, NSToolbarDelegate {
    static let contentWidth: CGFloat = 560
    private let navigation: SettingsNavigation

    init(page: SettingsPage) {
        navigation = SettingsNavigation(page: page)
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Self.contentWidth, height: page.contentHeight),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        title = String(localized: "TinySnip 设置")
        isReleasedWhenClosed = false
        let host = NSHostingView(rootView: SettingsView(navigation: navigation))
        host.sizingOptions = []
        contentView = host
        let settingsToolbar = NSToolbar(identifier: "TinySnip.Settings")
        settingsToolbar.delegate = self
        settingsToolbar.allowsUserCustomization = false
        settingsToolbar.displayMode = .iconAndLabel
        toolbar = settingsToolbar
        toolbarStyle = .preference
        select(page)
        center()
    }

    func select(_ page: SettingsPage) {
        toolbar?.selectedItemIdentifier = page.toolbarIdentifier
        guard navigation.page != page else { return }
        navigation.page = page

        var resizedFrame = frame
        let heightChange = page.contentHeight - contentRect(forFrameRect: frame).height
        resizedFrame.size.height += heightChange
        resizedFrame.origin.y -= heightChange
        if let screen {
            resizedFrame = constrainFrameRect(resizedFrame, to: screen)
        }
        setFrame(resizedFrame, display: true, animate: isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsPage.allCases.map(\.toolbarIdentifier)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarAllowedItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let page = SettingsPage(rawValue: identifier.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = page.title
        item.image = NSImage(systemSymbolName: page.symbol, accessibilityDescription: page.title)
        item.target = self
        item.action = #selector(selectToolbarItem(_:))
        return item
    }

    @objc private func selectToolbarItem(_ sender: NSToolbarItem) {
        guard let page = SettingsPage(rawValue: sender.itemIdentifier.rawValue) else { return }
        select(page)
    }
}

struct SettingsView: View {
    let navigation: SettingsNavigation
    @Bindable private var settings: AppSettings
    @State private var loginStatus = LoginItem.status
    @State private var hasScreenPermission = ScreenCapturePermission.hasAccess
    @State private var explainingPermission = false
    @State private var apiKeyDraft = ""
    @State private var apiKeyMessage: String?
    @State private var isChangingAPIKey = false
    @State private var connectionTestTask: Task<Void, Never>?
    @State private var isTestingConnection = false
    @State private var connectionTestMessage: String?
    @State private var connectionTestSucceeded = false
    @FocusState private var focusedField: SettingsField?
    private let refresh = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    private enum SettingsField: Hashable {
        case endpoint, model, apiKey
    }

    init(navigation: SettingsNavigation, settings: AppSettings = .shared) {
        self.navigation = navigation
        self.settings = settings
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                switch navigation.page {
                case .general: generalSection
                case .capture: captureSection
                case .translation: translationSection
                case .updates: updatesSection
                }
            }
            .id(navigation.page)
            .formStyle(.grouped)

            Divider()

            HStack {
                if navigation.page == .general {
                    Button("退出 TinySnip") { NSApp.terminate(nil) }
                        .controlSize(.small)
                }
                Text("版本 \(version)")
                Spacer()
                HStack(spacing: 8) {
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
        .frame(width: SettingsWindow.contentWidth)
        .background(Color(nsColor: .windowBackgroundColor))
        .preferredColorScheme(settings.appearance.colorScheme)
        .onChange(of: settings.appearance) { NSApp.appearance = settings.appearance.nsAppearance }
        .onChange(of: navigation.page) { _, _ in
            focusedField = nil
            clearKeyDraft()
        }
        .onChange(of: keyAccount) { clearKeyDraft() }
        .onChange(of: settings.aiTranslationModel) { cancelConnectionTest() }
        .onChange(of: settings.aiThinkingMode) { cancelConnectionTest() }
        .onChange(of: settings.aiTranslationEnabled) {
            if !settings.aiTranslationEnabled { clearKeyDraft() }
        }
        .onChange(of: apiKeyDraft) { connectionTestMessage = nil }
        .onReceive(refresh) { _ in
            hasScreenPermission = ScreenCapturePermission.hasAccess
            loginStatus = LoginItem.status
        }
        .onAppear { UpdateChecker.shared.checkIfDue() }
        .onDisappear { clearKeyDraft() }
    }

    private var generalSection: some View {
        Section {
            Picker("外观", selection: $settings.appearance) {
                ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
            }
            Picker("界面语言", selection: $settings.interfaceLanguage) {
                ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
            }
            note("重新打开 TinySnip 后生效。")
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
    }

    private var captureSection: some View {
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
    }

    private var translationSection: some View {
        Group {
            Section("系统翻译") {
                if #available(macOS 15.0, *) {
                    note("在本机处理文字。首次使用某种语言时，macOS 可能需要下载语言包。")
                } else {
                    note(settings.aiTranslationEnabled
                         ? "系统翻译需要 macOS 15 或更高版本。你也可以配置 AI 翻译。"
                         : "系统翻译需要 macOS 15 或更高版本。")
                }
            }

            Section("AI 翻译") {
                Toggle("启用 AI 翻译", isOn: $settings.aiTranslationEnabled)
                LabeledContent("接口地址") {
                    TextField("接口地址", text: $settings.aiTranslationEndpoint, prompt: Text(verbatim: "https://api.openai.com/v1"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.leading)
                        .lineLimit(1)
                        .frame(width: 255, alignment: .leading)
                        .focused($focusedField, equals: .endpoint)
                        .onSubmit { focusedField = .model }
                }
                note("可填服务地址（根地址或 /v1），也可填完整的 Chat Completions 接口。若服务使用自定义路径，请填完整接口。")
                TextField("模型", text: $settings.aiTranslationModel, prompt: Text(verbatim: "gpt-4o-mini"))
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                    .focused($focusedField, equals: .model)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: 12) {
                        Text("思考模式")
                        Spacer(minLength: 8)
                        Picker("思考模式", selection: $settings.aiThinkingMode) {
                            ForEach(AIThinkingMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    Text(settings.aiThinkingMode.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .animation(nil, value: settings.aiThinkingMode)
                }
                LabeledContent("API Key") {
                    VStack(alignment: .trailing, spacing: 6) {
                        Text(keyStatusLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        SecureField("新的 API Key", text: $apiKeyDraft)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .focused($focusedField, equals: .apiKey)
                        HStack {
                            Button("删除 API Key", role: .destructive) { changeAPIKey(remove: true) }
                                .disabled(keyStatus == .removed)
                            Button("保存 API Key") { changeAPIKey(remove: false) }
                                .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .disabled(keyAccount == nil || isChangingAPIKey || isTestingConnection)
                }
                if let apiKeyMessage {
                    Text(apiKeyMessage).font(.caption).foregroundStyle(.secondary)
                }
                note("支持 OpenAI 兼容接口。API Key 保存在钥匙串，本地 Ollama 可留空。")
                note("使用 AI 翻译时，原文会发送到配置的接口。测试连接只发送示例文字。")

                HStack(spacing: 10) {
                    Button("测试连接", action: runConnectionTest)
                        .disabled(!settings.aiTranslationEnabled || isTestingConnection || isChangingAPIKey
                                  || !settings.hasAIEndpointAndModel || keyAccount == nil
                                  || !apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if isTestingConnection {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在测试…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if let message = connectionTestMessage {
                        Label(message, systemImage: connectionTestSucceeded ? "checkmark.circle" : "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(connectionTestSucceeded ? .green : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var updatesSection: some View {
        Section {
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

    private var keyAccount: String? {
        guard navigation.page == .translation,
              (try? AITranslationService.resolvedEndpointURL(settings.aiTranslationEndpoint)) != nil else { return nil }
        return settings.aiKeychainAccount
    }

    private var keyStatus: AppSettings.AIKeyStatus {
        keyAccount.map { settings.aiKeyStatus(for: $0) } ?? .unknown
    }

    private var keyStatusLabel: LocalizedStringKey {
        guard keyAccount != nil else { return "请先填写有效的接口地址" }
        switch keyStatus {
        case .saved: return "已保存 API Key"
        case .removed: return "未配置 API Key"
        case .unknown: return "未确认（可能已有 API Key）"
        }
    }

    private func clearKeyDraft() {
        apiKeyDraft = ""
        apiKeyMessage = nil
        cancelConnectionTest()
    }

    private func cancelConnectionTest() {
        connectionTestTask?.cancel()
        connectionTestMessage = nil
    }

    private func changeAPIKey(remove: Bool) {
        guard let account = keyAccount, !isChangingAPIKey, !isTestingConnection else { return }
        let draft = apiKeyDraft
        let key = remove ? "" : draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard remove || !key.isEmpty else { return }
        isChangingAPIKey = true
        apiKeyMessage = nil
        Task {
            defer { isChangingAPIKey = false }
            do {
                try await TranslationKeychain.saveInBackground(key, endpoint: account)
                settings.recordAIKeyStatus(remove ? .removed : .saved, for: account)
                if keyAccount == account, apiKeyDraft == draft { apiKeyDraft = "" }
            } catch {
                if keyAccount == account { apiKeyMessage = error.localizedDescription }
            }
        }
    }

    private func runConnectionTest() {
        guard settings.aiTranslationEnabled, !isTestingConnection, !isChangingAPIKey,
              settings.hasAIEndpointAndModel, let account = keyAccount,
              apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        connectionTestMessage = nil
        connectionTestSucceeded = false
        isTestingConnection = true
        let config = AITranslationConfig(
            endpoint: settings.aiTranslationEndpoint,
            model: settings.aiTranslationModel,
            thinkingMode: settings.aiThinkingMode
        )
        let needsKey = !settings.isLocalhostAIEndpoint
        connectionTestTask = Task {
            defer {
                isTestingConnection = false
                connectionTestTask = nil
            }
            do {
                guard settings.aiTranslationEnabled, !Task.isCancelled else { return }
                let key = try await TranslationKeychain.readInBackground(endpoint: account)
                try Task.checkCancellation()
                guard settings.aiTranslationEnabled, keyAccount == account,
                      config.model == settings.aiTranslationModel,
                      config.thinkingMode == settings.aiThinkingMode else { return }
                settings.recordAIKeyStatus(key.isEmpty ? .removed : .saved, for: account)
                guard !needsKey || !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw AITranslationError.missingConfiguration
                }
                let result = try await AITranslationService.testConnection(config: config, apiKey: key)
                guard !Task.isCancelled else { return }
                connectionTestSucceeded = true
                connectionTestMessage = result.statusMessage
            } catch {
                guard !Task.isCancelled else { return }
                connectionTestMessage = error.localizedDescription
            }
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
        let registered = HotKeyCenter.shared.register(new)
        if registered {
            shortcut = new
            error = nil
        } else {
            error = String(localized: "\(new.display) 已被系统或其他应用占用，请换一个")
        }
        stop(restoreShortcut: !registered)
    }

    private func stop(restoreShortcut: Bool = true) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording, restoreShortcut { HotKeyCenter.shared.registerKeepingRetry(shortcut) }
        recording = false
    }
}
