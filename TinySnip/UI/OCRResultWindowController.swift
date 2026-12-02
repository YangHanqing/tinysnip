import AppKit
import SwiftUI

enum OCRResultMode: String, CaseIterable, Identifiable, Sendable {
    case edit
    case translate

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .edit: "编辑文本"
        case .translate: "翻译文本"
        }
    }
}

enum TranslationProvider: String, CaseIterable, Identifiable, Sendable {
    case system
    case ai

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .system: "系统翻译"
        case .ai: "AI 翻译"
        }
    }
}

@MainActor
@Observable
final class OCRResultViewModel {
    var mode: OCRResultMode = .edit
    private(set) var sessionID = UUID()
    var sourceText = "" {
        didSet {
            if sourceText != oldValue {
                clearResultsAndErrors()
            }
        }
    }
    var mergeLineBreaks: Bool = true
    var sourceLanguage: String = "en"
    var targetLanguage: String = "zh-Hans"
    var availableLanguages: [String] = LanguageTools.fallbackSupportedLanguages

    // System translation (macOS 15+)
    var systemTranslatedText: String = ""
    var isSystemTranslating: Bool = false
    var systemErrorMessage: String?

    // AI translation (OpenAI-compatible BYOK)
    var aiTranslatedText: String = ""
    var isAITranslating: Bool = false
    var aiErrorMessage: String?
    var showAIConfigPrompt: Bool = false

    var activeProvider: TranslationProvider = .system
    var clipboardError: String?

    @ObservationIgnored private var _systemEngine: AnyObject?
    @ObservationIgnored private var activeSystemJobID: UUID?
    @ObservationIgnored private var aiTask: Task<Void, Never>?
    @ObservationIgnored private var languageLoadTask: Task<Void, Never>?
    @ObservationIgnored var onRequestClose: (() -> Void)?

    @available(macOS 15.0, *)
    var systemEngine: SystemTranslationEngine {
        if let existing = _systemEngine as? SystemTranslationEngine {
            return existing
        }
        let engine = SystemTranslationEngine()
        engine.deliver = { [weak self] job, outcome in
            self?.handleSystemOutcome(job: job, outcome: outcome)
        }
        _systemEngine = engine
        return engine
    }

    static var supportsSystemTranslation: Bool {
        if #available(macOS 15.0, *) {
            return true
        }
        return false
    }

    var effectiveSourceText: String {
        mergeLineBreaks ? LanguageTools.mergeWrappedLines(sourceText) : sourceText
    }

    var activeTranslatedText: String {
        activeProvider == .ai ? aiTranslatedText : systemTranslatedText
    }

    var hasSourceText: Bool {
        !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isActiveTranslationRunning: Bool {
        activeProvider == .ai ? isAITranslating : isSystemTranslating
    }

    var activeTranslationError: String? {
        activeProvider == .ai ? aiErrorMessage : systemErrorMessage
    }

    var canCopyActiveTranslation: Bool {
        !isActiveTranslationRunning && !activeTranslatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var pickerLanguages: [String] {
        var list = availableLanguages
        for code in [sourceLanguage, targetLanguage] where !code.isEmpty && !list.contains(code) {
            list.insert(code, at: 0)
        }
        return list
    }

    func prepare(text: String, initialMode: OCRResultMode) {
        sessionID = UUID()
        if sourceText == text {
            clearResultsAndErrors()
        }
        sourceText = text
        mode = initialMode
        let detected = LanguageTools.detectLanguage(of: text)
        sourceLanguage = detected
        targetLanguage = LanguageTools.defaultTarget(forSource: detected)

        activeProvider = Self.supportsSystemTranslation ? .system : .ai
        if #available(macOS 15.0, *) {
            loadSupportedLanguages()
            if initialMode == .translate, hasSourceText {
                runSystemTranslation()
            }
        } else {
            availableLanguages = LanguageTools.fallbackSupportedLanguages
        }
    }

    func switchMode(to newMode: OCRResultMode) {
        guard mode != newMode else { return }
        clipboardError = nil
        mode = newMode
        if newMode == .translate, activeProvider == .system,
           hasSourceText, systemTranslatedText.isEmpty,
           !isSystemTranslating, systemErrorMessage == nil {
            runSystemTranslation()
        }
    }

    func selectProvider(_ provider: TranslationProvider) {
        guard provider != activeProvider else { return }
        activeProvider = provider
        clipboardError = nil
    }

    func swapLanguages() {
        let oldSource = sourceLanguage
        sourceLanguage = targetLanguage
        targetLanguage = oldSource
        translationOptionsChanged()
    }

    func translationOptionsChanged() {
        clearResultsAndErrors()
        if activeProvider == .system, hasSourceText {
            runSystemTranslation()
        }
    }

    func translate() {
        guard hasSourceText, !isActiveTranslationRunning else { return }
        clipboardError = nil
        if activeProvider == .ai {
            triggerAITranslation()
        } else {
            runSystemTranslation()
        }
    }

    private func clearResultsAndErrors() {
        cancelAllTranslations()
        systemTranslatedText = ""
        systemErrorMessage = nil
        aiTranslatedText = ""
        aiErrorMessage = nil
        showAIConfigPrompt = false
        clipboardError = nil
    }

    private func runSystemTranslation() {
        guard #available(macOS 15.0, *) else { return }
        let input = effectiveSourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else {
            systemTranslatedText = ""
            systemErrorMessage = String(localized: "原文为空，无法翻译。")
            isSystemTranslating = false
            return
        }

        if LanguageTools.sameLanguage(sourceLanguage, targetLanguage) {
            systemTranslatedText = effectiveSourceText
            systemErrorMessage = nil
            isSystemTranslating = false
            activeProvider = .system
            return
        }

        systemTranslatedText = ""
        systemErrorMessage = nil
        isSystemTranslating = true

        let jobID = UUID()
        activeSystemJobID = jobID
        systemEngine.enqueue(
            SystemTranslationEngine.Job(
                id: jobID,
                text: effectiveSourceText,
                source: sourceLanguage,
                target: targetLanguage
            )
        )
    }

    private func triggerAITranslation() {

        clipboardError = nil
        showAIConfigPrompt = false
        aiErrorMessage = nil

        let input = effectiveSourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else {
            aiErrorMessage = String(localized: "原文为空，无法翻译。")
            return
        }

        let settings = AppSettings.shared
        guard settings.hasAIEndpointAndModel else {
            activeProvider = .ai
            showAIConfigPrompt = true
            return
        }

        let config = AITranslationConfig(
            endpoint: settings.aiTranslationEndpoint,
            model: settings.aiTranslationModel
        )
        let keychainAccount = settings.aiKeychainAccount
        let isLocalhost = settings.isLocalhostAIEndpoint
        let source = sourceLanguage
        let target = targetLanguage
        let textToTranslate = effectiveSourceText

        aiTask?.cancel()
        activeProvider = .ai
        isAITranslating = true
        aiTranslatedText = ""

        aiTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let apiKey = try await TranslationKeychain.readInBackground(endpoint: keychainAccount)
                try Task.checkCancellation()

                if !isLocalhost, apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.isAITranslating = false
                    self.showAIConfigPrompt = true
                    return
                }

                let finalText = try await AITranslationService.translate(
                    text: textToTranslate,
                    source: source,
                    target: target,
                    config: config,
                    apiKey: apiKey
                ) { [weak self] partial in
                    guard !Task.isCancelled, let self, self.isAITranslating else { return }
                    self.aiTranslatedText = partial
                }
                guard !Task.isCancelled else { return }
                self.aiTranslatedText = finalText
                self.isAITranslating = false
                self.aiErrorMessage = nil
            } catch {
                guard !Task.isCancelled else { return }
                self.isAITranslating = false
                self.aiTranslatedText = ""
                self.aiErrorMessage = error.localizedDescription
            }
        }
    }

    func cancelAITranslation() {
        if isAITranslating {
            aiTranslatedText = ""
        }
        aiTask?.cancel()
        aiTask = nil
        isAITranslating = false
    }

    func cancelAllTranslations() {
        activeSystemJobID = nil
        if #available(macOS 15.0, *) {
            if let engine = _systemEngine as? SystemTranslationEngine {
                engine.cancelAll()
            }
        }
        isSystemTranslating = false
        cancelAITranslation()
    }

    func copyEditedAndClose(screen: NSScreen?) {
        guard hasSourceText else { return }
        copyText(sourceText, toast: String(localized: "已复制文字"), closeAfter: true, screen: screen)
    }

    func copyTranslationAndClose(screen: NSScreen?) {
        guard canCopyActiveTranslation else { return }
        copyText(activeTranslatedText, toast: String(localized: "已复制译文"), closeAfter: true, screen: screen)
    }

    func copySourceText(screen: NSScreen?) {
        guard hasSourceText else { return }
        copyText(sourceText, toast: String(localized: "已复制原文"), closeAfter: false, screen: screen)
    }

    func handleCommandReturn(screen: NSScreen?) {
        switch mode {
        case .edit:
            copyEditedAndClose(screen: screen)
        case .translate:
            if canCopyActiveTranslation {
                copyTranslationAndClose(screen: screen)
            }
        }
    }

    private func copyText(_ text: String, toast: String, closeAfter: Bool, screen: NSScreen?) {
        do {
            try DeliveryService.copyText(text)
            clipboardError = nil
            if closeAfter {
                onRequestClose?()
            }
            ToastHUD.show(toast, on: screen)
        } catch {
            clipboardError = error.localizedDescription
        }
    }

    @available(macOS 15.0, *)
    private func handleSystemOutcome(job: SystemTranslationEngine.Job, outcome: SystemTranslationEngine.Outcome) {
        guard activeSystemJobID == job.id else { return }
        activeSystemJobID = nil
        isSystemTranslating = false
        switch outcome {
        case .translated(let result):
            systemTranslatedText = result
            systemErrorMessage = nil
        case .cancelled:
            break
        case .failed(let message):
            systemErrorMessage = message
        }
    }

    @available(macOS 15.0, *)
    private func loadSupportedLanguages() {
        languageLoadTask?.cancel()
        languageLoadTask = Task { @MainActor [weak self] in
            let targets = await SystemTranslationEngine.supportedTargets()
            guard let self, !Task.isCancelled else { return }
            self.availableLanguages = targets
        }
    }
}

final class OCRResultPanel: NSWindow {
    weak var sourceEditor: NSTextView?
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        if let textView = firstResponder as? NSTextView, textView.hasMarkedText() {
            textView.cancelOperation(sender)
            return
        }
        onEscape?()
    }
}

@MainActor
final class OCRResultWindowController {
    static let shared = OCRResultWindowController()

    private let viewModel = OCRResultViewModel()
    private var window: OCRResultPanel?
    private var closeObserver: NSObjectProtocol?

    private init() {
        viewModel.onRequestClose = { [weak self] in
            self?.dismiss()
        }
    }

    func present(text: String, initialMode: OCRResultMode, on screen: NSScreen? = nil) {
        ToastHUD.dismiss()
        let targetScreen = screen ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main

        viewModel.prepare(text: text, initialMode: initialMode)

        let window = ensureWindow(on: targetScreen)

        if let targetScreen {
            centerWindow(window, on: targetScreen)
        } else {
            window.center()
        }

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.contentView?.layoutSubtreeIfNeeded()
        window.makeFirstResponder(window.sourceEditor)
    }

    func dismiss() {
        viewModel.cancelAllTranslations()
        window?.orderOut(nil)
        window?.close()
    }

    private func ensureWindow(on screen: NSScreen?) -> OCRResultPanel {
        if let existing = window {
            return existing
        }

        let size = NSSize(width: 820, height: 460)
        let origin = centeredOrigin(for: size, on: screen)
        let panel = OCRResultPanel(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        panel.title = String(localized: "识别结果")
        panel.titlebarSeparatorStyle = .line
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.contentMinSize = NSSize(width: 700, height: 360)
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.level = .normal
        panel.onEscape = { [weak self] in
            self?.dismiss()
        }
        installModePicker(on: panel)

        let rootView = OCRResultView(viewModel: viewModel) { [weak panel] in
            panel?.screen
        }
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.sizingOptions = []
        panel.contentView = hostingView

        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.viewModel.cancelAllTranslations()
            }
        }

        self.window = panel
        return panel
    }

    private func installModePicker(on panel: OCRResultPanel) {
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .right
        let host = NSHostingView(rootView: OCRResultModePicker(viewModel: viewModel))
        host.sizingOptions = []
        host.frame = NSRect(x: 0, y: 0, width: 236, height: 28)
        accessory.view = host
        panel.addTitlebarAccessoryViewController(accessory)
    }

    private func centerWindow(_ window: NSWindow, on screen: NSScreen) {
        let origin = centeredOrigin(for: window.frame.size, on: screen)
        window.setFrameOrigin(origin)
    }

    private func centeredOrigin(for size: NSSize, on screen: NSScreen?) -> NSPoint {
        guard let visible = screen?.visibleFrame else {
            return .zero
        }
        return NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.midY - size.height / 2
        )
    }
}
