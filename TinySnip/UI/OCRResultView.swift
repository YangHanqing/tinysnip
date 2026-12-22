import AppKit
import Carbon.HIToolbox
import SwiftUI

struct OCRResultView: View {
    @Bindable var viewModel: OCRResultViewModel
    let currentScreen: () -> NSScreen?

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 0) {
                HStack {
                    Label("原文", systemImage: "square.and.pencil")
                    Text("\(viewModel.sourceText.count) 字符")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("复制并关闭") { copySource() }
                        .font(.callout)
                        .help("⌘↩")
                        .disabled(!viewModel.hasSourceText)
                    copyButton(viewModel.sourceText, isSource: true)
                }
                .paneHeader()
                MacTextView(
                    text: $viewModel.sourceText,
                    isEditable: true,
                    sessionID: viewModel.sessionID,
                    onReturn: sourceReturnHandler,
                    onCommandReturn: copySource,
                    onEscape: OCRResultWindowController.shared.dismiss
                )
                .frame(maxHeight: .infinity)
                Divider()
                if viewModel.canTranslate {
                    translationControls
                } else {
                    Text("系统翻译需要 macOS 15 或更高版本。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                }
            }
            .pane()

            if viewModel.showsTranslations {
                if OCRResultViewModel.supportsSystemTranslation {
                    result(isAI: false)
                }
                if viewModel.aiTranslationEnabled {
                    result(isAI: true)
                }
            }
            if let error = viewModel.clipboardError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(Color(nsColor: .windowBackgroundColor))
        .background(systemTranslationHost)
        .onChange(of: viewModel.aiTranslationEnabled) { viewModel.translationAvailabilityChanged() }
        .preferredColorScheme(AppSettings.shared.appearance.colorScheme)
    }

    private var sourceReturnHandler: (() -> Void)? {
        guard viewModel.canTranslate else { return nil }
        return { viewModel.translate() }
    }

    private var translationControls: some View {
        HStack(spacing: 10) {
            languagePicker("源语言", selection: $viewModel.sourceLanguage)
            Button(action: viewModel.swapLanguages) {
                Label("交换源语言与目标语言", systemImage: "arrow.left.arrow.right")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("交换源语言与目标语言")
            .disabled(viewModel.sourceLanguage == viewModel.targetLanguage)
            languagePicker("目标语言", selection: $viewModel.targetLanguage)
            Spacer(minLength: 0)
            Toggle("合并换行", isOn: Binding(
                get: { viewModel.mergeLineBreaks },
                set: {
                    viewModel.mergeLineBreaks = $0
                    viewModel.translationOptionsChanged()
                }
            ))
            .toggleStyle(.checkbox)
            .lineLimit(1)
            .layoutPriority(-1)
            .help("自动合并同一段落内的 OCR 视觉换行，提升长句翻译连贯性")
            Button(action: viewModel.translate) {
                HStack(spacing: 6) {
                    Image(systemName: "character.bubble")
                    Image(systemName: "return").font(.caption)
                }
                .padding(.horizontal, 4)
                .accessibilityLabel("翻译")
            }
            .buttonStyle(.borderedProminent)
            .help(viewModel.sendsTextToAI
                  ? "回车翻译并将原文发送到配置的 AI 接口，Shift + 回车换行"
                  : "回车翻译，Shift + 回车换行")
            .disabled(!viewModel.hasSourceText || !viewModel.canTranslate || viewModel.isTranslating)
        }
        .padding(.horizontal, 14)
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
        .frame(maxWidth: 138, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func timingDescription(_ model: String) -> String {
        guard let duration = viewModel.aiTiming.duration else {
            return String(localized: "模型：\(model)")
        }
        return String(localized: "模型：\(model)，请求耗时：\(AITranslationTiming.elapsedLabel(duration))")
    }

    private func result(isAI: Bool) -> some View {
        let text = isAI ? viewModel.aiTranslatedText : viewModel.systemTranslatedText
        let running = isAI ? viewModel.isAITranslating : viewModel.isSystemTranslating
        let error = isAI ? viewModel.aiErrorMessage : viewModel.systemErrorMessage
        let retry = isAI ? viewModel.triggerAITranslation : viewModel.runSystemTranslation
        let title: LocalizedStringKey = isAI ? "AI 翻译" : "系统翻译"
        return VStack(spacing: 0) {
            HStack {
                Label {
                    Text(title)
                } icon: {
                    Image(systemName: isAI ? "sparkles" : "globe")
                        .foregroundStyle(isAI ? Color.indigo : Color.teal)
                }
                if isAI, let model = viewModel.aiTiming.model {
                    HStack(spacing: 5) {
                        Text(verbatim: model)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let elapsed = viewModel.aiTiming.duration {
                            Text(verbatim: AITranslationTiming.elapsedLabel(elapsed))
                                .monospacedDigit()
                                .fixedSize()
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .layoutPriority(-1)
                    .help(timingDescription(model))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(timingDescription(model))
                }
                Spacer()
                if running {
                    let runningLabel: LocalizedStringKey = isAI && viewModel.isAIThinking ? "模型正在思考…" : "正在翻译…"
                    ProgressView().controlSize(.small)
                        .accessibilityLabel(runningLabel)
                    if isAI {
                        Button("停止", action: viewModel.cancelAITranslation)
                    }
                } else if !text.isEmpty {
                    copyButton(text, isSource: false)
                }
            }
            .paneHeader()
            Group {
                if !text.isEmpty {
                    MacTextView(
                        text: .constant(text),
                        isEditable: false,
                        onReturn: viewModel.translate,
                        onCommandReturn: {
                            if !running {
                                viewModel.copy(text, isSource: false, closeAfter: true, screen: currentScreen())
                            }
                        },
                        onEscape: OCRResultWindowController.shared.dismiss
                    )
                } else if running {
                    if isAI && viewModel.isAIThinking {
                        VStack(spacing: 6) {
                            Text("模型正在思考…")
                            if viewModel.aiThinkingMode == .followDefault {
                                Text("可在翻译设置中切换为“尽量关闭”以加快返回")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } else {
                        Text("正在翻译…")
                    }
                } else if isAI && viewModel.showAIConfigPrompt {
                    VStack(spacing: 10) {
                        Text("在翻译设置中填写接口地址和模型。远程接口还需要 API Key。")
                        Button("打开翻译设置…") { AppDelegate.openSettings(.translation) }
                    }
                } else if let error {
                    VStack(spacing: 8) {
                        ScrollView {
                            Text(error).textSelection(.enabled)
                        }
                        Button("重试", action: retry)
                    }
                } else if isAI && viewModel.aiTiming.wasCancelled {
                    VStack(spacing: 8) {
                        Text("翻译已取消")
                        Button("重试", action: retry)
                            .disabled(!viewModel.hasSourceText)
                    }
                } else {
                    Button("翻译", action: retry)
                        .disabled(!viewModel.hasSourceText)
                }
            }
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, text.isEmpty ? 14 : 0)
            .padding(.bottom, 8)
        }
        .pane()
    }

    private func copyButton(_ text: String, isSource: Bool) -> some View {
        Button {
            viewModel.copy(text, isSource: isSource, closeAfter: false, screen: currentScreen())
        } label: {
            Label(isSource ? "复制原文" : "复制译文", systemImage: "doc.on.doc")
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .help(isSource ? "复制原文" : "复制译文")
        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func copySource() {
        viewModel.copy(viewModel.sourceText, isSource: true, closeAfter: true, screen: currentScreen())
    }

    @ViewBuilder
    private var systemTranslationHost: some View {
        if #available(macOS 15.0, *) {
            SystemTranslationHost(engine: viewModel.systemEngine)
        }
    }
}

private extension View {
    func paneHeader() -> some View {
        font(.body.weight(.semibold))
            .buttonStyle(.borderless)
            .frame(height: 22)
            .padding(.horizontal, 16)
            .padding(.top, 10)
    }

    func pane() -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor), in: shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.1)))
    }
}

// MARK: - NSTextView Bridge (IME & Shortcut Safe)

private struct MacTextView: NSViewRepresentable {
    @Binding var text: String
    let isEditable: Bool
    var sessionID: UUID?
    let onReturn: (() -> Void)?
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
        textView.font = .systemFont(ofSize: 15)
        textView.setAccessibilityLabel(String(localized: isEditable ? "原文" : "译文"))
        textView.textContainerInset = NSSize(width: 11, height: 10)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.onReturn = onReturn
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
        textView.onReturn = onReturn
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

final class ResultNSTextView: NSTextView {
    var onReturn: (() -> Void)?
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
        if keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter {
            let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if modifiers == .command {
                onCommandReturn?()
                return
            }
            if modifiers.isEmpty, let onReturn {
                if !event.isARepeat { onReturn() }
                return
            }
            if modifiers == .shift && isEditable {
                insertNewline(nil)
                return
            }
        }
        super.keyDown(with: event)
    }
}
