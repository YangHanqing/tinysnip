import AppKit
import SwiftUI

@MainActor
enum ToastHUD {
    private static var currentPanel: NSPanel?
    private static var dismissWorkItem: DispatchWorkItem?

    static func show(_ message: String, on screen: NSScreen? = nil) {
        dismissWorkItem?.cancel()
        currentPanel?.orderOut(nil)

        let targetScreen = screen ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        guard let targetScreen else { return }

        let view = NSHostingView(rootView: ToastPillView(message: message))
        let fitting = view.fittingSize
        let size = NSSize(width: max(140, fitting.width), height: max(40, fitting.height))

        let origin = NSPoint(
            x: targetScreen.visibleFrame.midX - size.width / 2,
            y: targetScreen.visibleFrame.minY + 84
        )

        let panel = NSPanel(
            contentRect: NSRect(origin: origin, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .transient]
        panel.contentView = view
        panel.alphaValue = 0
        panel.orderFrontRegardless()

        currentPanel = panel

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            panel.animator().alphaValue = 1
        }

        let workItem = DispatchWorkItem { [weak panel] in
            guard let panel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.25
                panel.animator().alphaValue = 0
            }, completionHandler: {
                MainActor.assumeIsolated {
                    panel.orderOut(nil)
                    if currentPanel === panel {
                        currentPanel = nil
                    }
                }
            })
        }
        dismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.35, execute: workItem)
    }
}

private struct ToastPillView: View {
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color(nsColor: NSColor(srgbRed: 0.06, green: 0.72, blue: 0.48, alpha: 1)))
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
