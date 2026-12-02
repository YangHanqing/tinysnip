import AppKit
import Carbon.HIToolbox
import SwiftUI

struct OCRResultView: View {
    @Bindable var viewModel: OCRResultViewModel
    let currentScreen: () -> NSScreen?

    private var isTranslationMode: Bool { viewModel.mode == .translate }

    var body: some View {
        VStack(spacing: 0) {
            if isTranslationMode {
                translationControls
                Divider()
            }

            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if isTranslationMode {
                        paneTitle("原文")
                    }
                    MacTextView(
                        text: $viewModel.sourceText,
                        isEditable: true,
                        sessionID: viewModel.sessionID,
                        onCommandReturn: copyAndClose,
                        onEscape: OCRResultWindowController.shared.dismiss
                    )
                    .frame(maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))

                if isTranslationMode {
                    Divider()
                    VStack(spacing: 0) {
                        paneTitle("译文")
                        translationResult
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor))
                }
            }

            if let error = viewModel.clipboardError {
                Divider()
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }

            Divider()
            footer
        }
        .frame(minWidth: 700, minHeight: 360)
        .background(Color(nsColor: .windowBackgroundColor))
        .background(systemTranslationHost)
        .preferredColorScheme(AppSettings.shared.appearance.colorScheme)
    }

    private var translationControls: some View {
        HStack(spacing: 8) {
            languagePicker("源语言", selection: $viewModel.sourceLanguage)
            Button {
                viewModel.swapLanguages()
            } label: {
                Label("交换源语言与目标语言", systemImage: "arrow.left.arrow.right")
                    .labelStyle(.iconOnly)
            }
            .help("交换源语言与目标语言")
            .disabled(viewModel.sourceLanguage == viewModel.targetLanguage)

            languagePicker("目标语言", selection: $viewModel.targetLanguage)
            Spacer(minLength: 12)

            if OCRResultViewModel.supportsSystemTranslation {
                Picker("翻译方式", selection: Binding(
                    get: { viewModel.activeProvider },
                    set: { viewModel.selectProvider($0) }
                )) {
                    ForEach(TranslationProvider.allCases) { provider in
                        Text(provider.title).tag(provider)
                    }
                }
                .labelsHidden()
                .fixedSize()
            } else {
                Text(TranslationProvider.ai.title)
                    .foregroundStyle(.secondary)
            }

            if viewModel.activeProvider == .ai && viewModel.isAITranslating {
                Button("停止", action: viewModel.cancelAITranslation)
            } else {
                Button(action: viewModel.translate) {
                    if viewModel.canCopyActiveTranslation {
                        Text("重新翻译")
                    } else {
                        Text(String(localized: "ocr.translate.action", defaultValue: "翻译"))
                    }
                }
                .disabled(!viewModel.hasSourceText || viewModel.isActiveTranslationRunning)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func languagePicker(_ label: LocalizedStringKey, selection: Binding<String>) -> some View {
        Picker(label, selection: Binding(
            get: { selection.wrappedValue },
            set: {
                selection.wrappedValue = $0
                viewModel.translationOptionsChanged()
            }
        )) {
            ForEach(viewModel.pickerLanguages, id: \.self) { code in
                Text(LanguageTools.displayName(code)).tag(code)
            }
        }
        .labelsHidden()
        .help(label)
        .frame(width: 152)
    }

    private func paneTitle(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.top, 12)
    }

    @ViewBuilder
    private var translationResult: some View {
        if !viewModel.activeTranslatedText.isEmpty {
            VStack(spacing: 0) {
                MacTextView(
                    text: .constant(viewModel.activeTranslatedText),
                    isEditable: false,
                    onCommandReturn: copyAndClose,
                    onEscape: OCRResultWindowController.shared.dismiss
                )
                if viewModel.isActiveTranslationRunning {
                    progress
                        .padding(10)
                }
            }
        } else if viewModel.isActiveTranslationRunning {
            progress
        } else if viewModel.activeProvider == .ai && viewModel.showAIConfigPrompt {
            VStack(spacing: 10) {
                Text("配置 AI 翻译")
                    .font(.headline)
                Text("在翻译设置中填写接口地址和模型。远程接口还需要 API Key。")
                    .foregroundStyle(.secondary)
                Button("打开翻译设置…") {
                    AppDelegate.openSettings(.translation)
                }
            }
            .multilineTextAlignment(.center)
            .padding(20)
        } else if let error = viewModel.activeTranslationError {
            VStack(spacing: 10) {
                Label("翻译失败", systemImage: "exclamationmark.triangle")
                    .font(.headline)
                Text(error)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Button("重试", action: viewModel.translate)
            }
            .multilineTextAlignment(.center)
            .padding(20)
        } else {
            Text(viewModel.activeProvider == .ai
                 ? "点击“翻译”会将原文发送到你配置的 AI 接口。"
                 : "点击“翻译”以查看译文。")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(20)
        }
    }

    private var progress: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("正在翻译…")
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if isTranslationMode {
                Toggle("合并换行", isOn: Binding(
                    get: { viewModel.mergeLineBreaks },
                    set: {
                        viewModel.mergeLineBreaks = $0
                        viewModel.translationOptionsChanged()
                    }
                ))
                .toggleStyle(.checkbox)
                .help("自动合并同一段落内的 OCR 视觉换行，提升长句翻译连贯性")
            } else {
                Text("\(viewModel.sourceText.count) 字符")
                    .monospacedDigit()
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if isTranslationMode {
                Button("复制原文") {
                    viewModel.copySourceText(screen: currentScreen())
                }
                .disabled(!viewModel.hasSourceText)
            }

            Button(isTranslationMode ? "复制译文并关闭" : "复制并关闭", action: copyAndClose)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .help("⌘↩")
                .disabled(isTranslationMode ? !viewModel.canCopyActiveTranslation : !viewModel.hasSourceText)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func copyAndClose() {
        viewModel.handleCommandReturn(screen: currentScreen())
    }

    @ViewBuilder
    private var systemTranslationHost: some View {
        if #available(macOS 15.0, *) {
            SystemTranslationHost(engine: viewModel.systemEngine)
        }
    }
}

struct OCRResultModePicker: View {
    @Bindable var viewModel: OCRResultViewModel

    var body: some View {
        Picker("模式", selection: Binding(
            get: { viewModel.mode },
            set: { viewModel.switchMode(to: $0) }
        )) {
            ForEach(OCRResultMode.allCases) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal, 6)
        .preferredColorScheme(AppSettings.shared.appearance.colorScheme)
    }
}

// MARK: - NSTextView Bridge (IME & Shortcut Safe)

private struct MacTextView: NSViewRepresentable {
    @Binding var text: String
    let isEditable: Bool
    var sessionID: UUID?
    let onCommandReturn: () -> Void
    let onEscape: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay

        let textView = ResultNSTextView()
        textView.delegate = context.coordinator
        textView.isEditable = isEditable
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = isEditable
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.drawsBackground = false
        textView.textColor = .labelColor
        textView.font = .systemFont(ofSize: NSFont.systemFontSize)
        textView.setAccessibilityLabel(String(localized: isEditable ? "原文" : "译文"))
        textView.textContainerInset = NSSize(width: 11, height: 10)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.onCommandReturn = onCommandReturn
        textView.onEscape = onEscape
        textView.string = text

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let beganSession = context.coordinator.parent.sessionID != sessionID
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? ResultNSTextView else { return }
        textView.onCommandReturn = onCommandReturn
        textView.onEscape = onEscape
        if beganSession {
            textView.unmarkText()
            textView.breakUndoCoalescing()
            textView.undoManager?.removeAllActions()
            textView.string = text
            let start = NSRange(location: 0, length: 0)
            textView.setSelectedRange(start)
            textView.scrollRangeToVisible(start)
        } else if !textView.hasMarkedText(), textView.string != text {
            let selection = textView.selectedRange()
            textView.string = text
            if NSMaxRange(selection) <= (text as NSString).length {
                textView.setSelectedRange(selection)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MacTextView

        init(parent: MacTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard parent.isEditable,
                  let textView = notification.object as? NSTextView,
                  !textView.hasMarkedText() else {
                return
            }
            parent.text = textView.string
        }
    }
}

private final class ResultNSTextView: NSTextView {
    var onCommandReturn: (() -> Void)?
    var onEscape: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if isEditable, let panel = window as? OCRResultPanel {
            panel.sourceEditor = self
        }
    }

    override func keyDown(with event: NSEvent) {
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }

        let keyCode = Int(event.keyCode)
        if keyCode == kVK_Escape {
            onEscape?()
            return
        }
        if (keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter),
           event.modifierFlags.contains(.command) {
            onCommandReturn?()
            return
        }
        super.keyDown(with: event)
    }
}
