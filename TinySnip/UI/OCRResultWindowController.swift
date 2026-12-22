import AppKit
import SwiftUI

enum OCRResultMode {
    case edit
    case translate
}

/// Metadata belongs to a single translation attempt, not the live settings.
struct AITranslationTiming {
    private(set) var attemptID: UUID?
    private(set) var model: String?
    private var began: ContinuousClock.Instant?
    private(set) var duration: Duration?
    private(set) var wasCancelled = false

    mutating func begin(_ id: UUID) {
        self = Self()
        attemptID = id
    }

    mutating func start(_ id: UUID, model: String, at instant: ContinuousClock.Instant = .now) {
        guard attemptID == id, began == nil else { return }
        self.model = model
        began = instant
    }

    mutating func finish(_ id: UUID, at instant: ContinuousClock.Instant = .now, cancelled: Bool = false) {
        guard attemptID == id else { return }
        duration = began.map { $0.duration(to: instant) }
        wasCancelled = cancelled
        attemptID = nil
    }

    static func elapsedLabel(_ duration: Duration, locale: Locale = .current) -> String {
        let parts = duration.components
        let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        return seconds.formatted(.number.precision(.fractionLength(1)).locale(locale)) + " s"
    }
}

@MainActor
@Observable
final class OCRResultViewModel {
    @ObservationIgnored private let settings: AppSettings

    init(settings: AppSettings? = nil) { self.settings = settings ?? .shared }

    var aiTranslationEnabled: Bool { settings.aiTranslationEnabled }
    var aiThinkingMode: AIThinkingMode { settings.aiThinkingMode }
    var canTranslate: Bool { Self.supportsSystemTranslation || aiTranslationEnabled }
    var sendsTextToAI: Bool { aiTranslationEnabled && settings.hasAIEndpointAndModel }

    func translationAvailabilityChanged() {
        guard !aiTranslationEnabled else { return }
        cancelAITranslation()
        aiTiming = AITranslationTiming()
        aiTranslatedText = ""
        isAIThinking = false
        aiErrorMessage = nil
        showAIConfigPrompt = false
    }

    private(set) var showsTranslations = false
    private(set) var sessionID = UUID()
    var sourceText = "" {
        didSet {
            if sourceText != oldValue {
                clearResultsAndErrors()
            }
        }
    }
    private var hasRequestedTranslation = false
    var mergeLineBreaks: Bool = true
    var sourceLanguage: String = "en"
    var targetLanguage: String = "zh-Hans"
    var availableLanguages: [String] = LanguageTools.fallbackSupportedLanguages

    // System translation (macOS 15+)
    var systemTranslatedText: String = ""
    var isSystemTranslating: Bool = false
    var systemErrorMessage: String?

    // AI translation (OpenAI-compatible BYOK)
    private(set) var aiTiming = AITranslationTiming()
    var aiTranslatedText: String = ""
    var isAITranslating: Bool = false
    var isAIThinking: Bool = false
    var aiErrorMessage: String?
    var showAIConfigPrompt: Bool = false

    var clipboardError: String?

    @ObservationIgnored private var _systemEngine: AnyObject?
    @ObservationIgnored private var activeSystemJobID: UUID?
    @ObservationIgnored private var aiTask: Task<Void, Never>?
    @ObservationIgnored private var languageLoadTask: Task<Void, Never>?
    @ObservationIgnored var onExpand: (() -> Void)?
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

    var hasSourceText: Bool {
        !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var isTranslating: Bool { isSystemTranslating || isAITranslating }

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
        showsTranslations = false
        let detected = LanguageTools.detectLanguage(of: text)
        sourceLanguage = detected
        targetLanguage = LanguageTools.defaultTarget(forSource: detected)

        if #available(macOS 15.0, *) {
            loadSupportedLanguages()
        }
        if initialMode == .translate {
            translate()
        }
    }

    func swapLanguages() {
        let oldSource = sourceLanguage
        sourceLanguage = targetLanguage
        targetLanguage = oldSource
        translationOptionsChanged()
    }

    func translationOptionsChanged() {
        let refresh = hasRequestedTranslation
        clearResultsAndErrors()
        if refresh {
            translate()
        }
    }

    func translate() {
        guard hasSourceText, canTranslate, !isTranslating else { return }
        clipboardError = nil
        if !showsTranslations {
            showsTranslations = true
            onExpand?()
        }
        runSystemTranslation()
        triggerAITranslation()
    }

    private func clearResultsAndErrors() {
        hasRequestedTranslation = false
        cancelAllTranslations()
        aiTiming = AITranslationTiming()
        systemTranslatedText = ""
        systemErrorMessage = nil
        aiTranslatedText = ""
        isAIThinking = false
        aiErrorMessage = nil
        showAIConfigPrompt = false
        clipboardError = nil
    }

    func runSystemTranslation() {
        guard #available(macOS 15.0, *), !isSystemTranslating else { return }
        let input = effectiveSourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else {
            systemTranslatedText = ""
            systemErrorMessage = String(localized: "原文为空，无法翻译。")
            isSystemTranslating = false
            return
        }

        hasRequestedTranslation = true
        if LanguageTools.sameLanguage(sourceLanguage, targetLanguage) {
            systemTranslatedText = effectiveSourceText
            systemErrorMessage = nil
            isSystemTranslating = false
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

    func triggerAITranslation() {
        guard aiTranslationEnabled, !isAITranslating else { return }
        aiTiming = AITranslationTiming()

        clipboardError = nil
        showAIConfigPrompt = false
        aiErrorMessage = nil

        let input = effectiveSourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else {
            aiErrorMessage = String(localized: "原文为空，无法翻译。")
            return
        }

        hasRequestedTranslation = true
        guard settings.hasAIEndpointAndModel else {
            showAIConfigPrompt = true
            return
        }

        let config = AITranslationConfig(
            endpoint: settings.aiTranslationEndpoint,
            model: settings.aiTranslationModel,
            thinkingMode: settings.aiThinkingMode
        )
        let keychainAccount = settings.aiKeychainAccount
        let isLocalhost = settings.isLocalhostAIEndpoint
        let source = sourceLanguage
        let target = targetLanguage
        let textToTranslate = effectiveSourceText

        aiTask?.cancel()
        let id = UUID()
        aiTiming.begin(id)
        isAITranslating = true
        isAIThinking = false
        aiTranslatedText = ""

        aiTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            guard self.aiTranslationEnabled else {
                self.translationAvailabilityChanged()
                return
            }
            do {
                let apiKey = try await TranslationKeychain.readInBackground(endpoint: keychainAccount)
                try Task.checkCancellation()
                guard self.aiTiming.attemptID == id else { return }
                guard self.aiTranslationEnabled else {
                    self.translationAvailabilityChanged()
                    return
                }

                if !isLocalhost, apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.aiTiming.finish(id)
                    self.isAITranslating = false
                    self.isAIThinking = false
                    self.showAIConfigPrompt = true
                    return
                }

                let finalText = try await AITranslationService.translate(
                    text: textToTranslate,
                    source: source,
                    target: target,
                    config: config,
                    apiKey: apiKey,
                    onRequestStart: { [weak self] model in
                        guard !Task.isCancelled, let self, self.aiTranslationEnabled, self.aiTiming.attemptID == id else {
                            throw CancellationError()
                        }
                        self.aiTiming.start(id, model: model)
                    },
                    onThinking: { [weak self] in
                        guard !Task.isCancelled, let self, self.isAITranslating, self.aiTranslationEnabled, self.aiTiming.attemptID == id else { return }
                        self.isAIThinking = true
                    },
                    onPartial: { [weak self] partial in
                        guard !Task.isCancelled, let self, self.isAITranslating, self.aiTranslationEnabled, self.aiTiming.attemptID == id else { return }
                        self.isAIThinking = false
                        self.aiTranslatedText = partial
                    }
                )
                guard !Task.isCancelled, self.aiTiming.attemptID == id else { return }
                guard self.aiTranslationEnabled else {
                    self.translationAvailabilityChanged()
                    return
                }
                self.aiTiming.finish(id)
                self.aiTranslatedText = finalText
                self.isAITranslating = false
                self.isAIThinking = false
                self.aiErrorMessage = nil
            } catch {
                guard !Task.isCancelled, self.aiTiming.attemptID == id else { return }
                guard self.aiTranslationEnabled else {
                    self.translationAvailabilityChanged()
                    return
                }
                self.isAITranslating = false
                self.isAIThinking = false
                self.aiTiming.finish(id)
                self.aiTranslatedText = ""
                self.aiErrorMessage = error.localizedDescription
            }
        }
    }

    func cancelAITranslation() {
        if isAITranslating {
            aiTranslatedText = ""
        }
        if let id = aiTiming.attemptID { aiTiming.finish(id, cancelled: true) }
        aiTask?.cancel()
        aiTask = nil
        isAITranslating = false
        isAIThinking = false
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

    func copy(_ text: String, isSource: Bool, closeAfter: Bool, screen: NSScreen?) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let toast = isSource ? String(localized: "已复制原文") : String(localized: "已复制译文")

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

        let window = ensureWindow(on: targetScreen)
        window.contentMinSize = NSSize(width: 560, height: 250)
        if !window.styleMask.contains(.fullScreen) {
            window.setContentSize(NSSize(width: window.frame.width, height: 260))
        }
        viewModel.prepare(text: text, initialMode: initialMode)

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

        let size = NSSize(width: 640, height: 260)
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
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.level = .normal
        panel.onEscape = { [weak self] in
            self?.dismiss()
        }
        viewModel.onExpand = { [weak panel] in
            guard let panel else { return }
            let system = OCRResultViewModel.supportsSystemTranslation
            panel.contentMinSize = NSSize(width: 560, height: system ? 470 : 340)
            guard !panel.styleMask.contains(.fullScreen) else { return }
            var frame = panel.frame
            let top = frame.maxY
            frame.size.height = max(frame.height, system ? 590 : 450)
            if let visible = panel.screen?.visibleFrame {
                frame.size.height = min(frame.height, visible.height)
                frame.origin.y = max(visible.minY, top - frame.height)
            } else {
                frame.origin.y = top - frame.height
            }
            panel.setFrame(frame, display: true)
        }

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
