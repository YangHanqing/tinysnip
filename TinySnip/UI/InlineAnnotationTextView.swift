import AppKit
import Carbon.HIToolbox

/// NSTextView tailored for inline canvas text annotations:
/// preserves IME marked-text composition (Simplified Chinese Pinyin, etc.) and commits cleanly on Esc / ⌘Return.
final class InlineAnnotationTextView: NSTextView {
    var onCommit: (() -> Void)?
    var onTextChange: ((String) -> Void)?

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        configure()
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func configure() {
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isVerticallyResizable = true
        isHorizontallyResizable = true
        textContainerInset = NSSize(width: 4, height: 3)
        textContainer?.widthTracksTextView = false
        textContainer?.containerSize = NSSize(width: 1200, height: 1200)
        drawsBackground = true
        backgroundColor = NSColor.black.withAlphaComponent(0.28)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.borderWidth = 1.2
        layer?.borderColor = NSColor.white.withAlphaComponent(0.85).cgColor
        insertionPointColor = .white
    }

    func applyStyle(color: AnnotationColor, fontSize: CGFloat) {
        font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
        textColor = color.nsColor
        insertionPointColor = color == .white ? .white : color.nsColor
        typingAttributes = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
            .foregroundColor: color.nsColor
        ]
    }

    override func didChangeText() {
        super.didChangeText()
        onTextChange?(string)
    }

    override func keyDown(with event: NSEvent) {
        // Never intercept keys while IME composition / candidate selection is active.
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }

        let keyCode = Int(event.keyCode)
        if keyCode == kVK_Escape {
            onCommit?()
            return
        }
        if (keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter),
           event.modifierFlags.contains(.command) {
            onCommit?()
            return
        }

        super.keyDown(with: event)
    }
}
