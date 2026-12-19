import AppKit
import SwiftUI

private final class CaptureToastPanel: NSPanel, CaptureExcludedWindow {}

@MainActor
enum ToastHUD {
    private static var currentPanel: NSPanel?
    private static var dismissWorkItem: DispatchWorkItem?

    static func dismiss() {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        currentPanel?.orderOut(nil)
        currentPanel = nil
    }

    static func show(_ message: String, on screen: NSScreen? = nil) {
        presentPanel(
            on: screen,
            ignoresMouseEvents: true,
            duration: 1.35
        ) {
            ToastPillView(message: message)
        }
    }

    static func showCaptureNotice(_ message: String, on screen: NSScreen?) {
        presentPanel(
            on: screen, ignoresMouseEvents: true, duration: 2.5,
            level: NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        ) {
            ToastPillView(message: message, isWarning: true)
        }
    }

    static func showOCRResult(
        on screen: NSScreen? = nil,
        showTranslate: Bool,
        onEdit: @escaping @MainActor () -> Void,
        onTranslate: @escaping @MainActor () -> Void
    ) {
        presentPanel(
            on: screen,
            ignoresMouseEvents: false,
            duration: 5.0
        ) {
            OCRActionCapsuleView(
                showTranslate: showTranslate,
                onHoverChanged: { isHovering in
                    if isHovering {
                        pauseDismissTimer()
                    } else {
                        scheduleDismiss(after: 2.0)
                    }
                },
                onEdit: {
                    dismiss()
                    onEdit()
                },
                onTranslate: {
                    dismiss()
                    onTranslate()
                },
                onClose: {
                    dismiss()
                }
            )
        }
    }

    private static func presentPanel<Content: View>(
        on screen: NSScreen?,
        ignoresMouseEvents: Bool,
        duration: TimeInterval,
        level: NSWindow.Level = .statusBar,
        @ViewBuilder content: () -> Content
    ) {
        dismiss()

        let targetScreen = screen ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let targetScreen else { return }

        let view = NSHostingView(rootView: content())
        let fitting = view.fittingSize
        let size = NSSize(width: max(140, fitting.width), height: max(40, fitting.height))

        let origin = NSPoint(
            x: targetScreen.visibleFrame.midX - size.width / 2,
            y: targetScreen.visibleFrame.minY + 84
        )

        let panel = CaptureToastPanel(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = level
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = ignoresMouseEvents
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .transient]
        panel.contentView = view
        panel.alphaValue = 0
        panel.orderFrontRegardless()

        currentPanel = panel

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            panel.animator().alphaValue = 1
        }

        scheduleDismiss(after: duration, panel: panel)
    }

    private static func pauseDismissTimer() {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
    }

    private static func scheduleDismiss(after delay: TimeInterval, panel: NSPanel? = nil) {
        let targetPanel = panel ?? currentPanel
        guard let targetPanel, targetPanel === currentPanel else { return }

        dismissWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak targetPanel] in
            guard let targetPanel, currentPanel === targetPanel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                targetPanel.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated {
                    if currentPanel === targetPanel {
                        targetPanel.orderOut(nil)
                        currentPanel = nil
                        dismissWorkItem = nil
                    }
                }
            })
        }
        dismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }
}

private struct ToastPillView: View {
    let message: String
    var isWarning = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isWarning ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isWarning ? Color.orange : Color(nsColor: NSColor(srgbRed: 0.06, green: 0.72, blue: 0.48, alpha: 1)))
                .font(.system(size: 16, weight: .semibold))
            Text(message)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThickMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
    }
}

private struct OCRActionCapsuleView: View {
    let showTranslate: Bool
    let onHoverChanged: (Bool) -> Void
    let onEdit: () -> Void
    let onTranslate: () -> Void
    let onClose: () -> Void

    private let accent = Color(nsColor: NSColor(srgbRed: 0.06, green: 0.72, blue: 0.48, alpha: 1))

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(accent)
                    .font(.system(size: 15, weight: .semibold))
                Text("已复制文字")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
            }

            Divider()
                .frame(height: 16)

            capsuleActionButton(title: "编辑文本", systemImage: "square.and.pencil", action: onEdit)

            if showTranslate {
                capsuleActionButton(title: "翻译文本", systemImage: "translate", action: onTranslate)
            }

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(Color.primary.opacity(0.06), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("关闭")
            .accessibilityLabel("关闭")
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .background(.ultraThickMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.14), lineWidth: 0.6))
        .onHover(perform: onHoverChanged)
    }

    private func capsuleActionButton(
        title: LocalizedStringKey,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 11.5, weight: .medium))
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.09), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
