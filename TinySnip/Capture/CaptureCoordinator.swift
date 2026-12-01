import AppKit
import SwiftUI

@MainActor
final class CaptureCoordinator {
    static let shared = CaptureCoordinator()

    private struct ActiveDisplaySession {
        let snapshot: DisplaySnapshot
        let effectCache: EffectImageCache
        let window: OverlayWindow
        let canvas: OverlayCanvasView
        let state: CaptureSessionState
    }

    private var activeSessions: [ActiveDisplaySession] = []
    private var isStarting = false
    private var isShowingSavePanel = false
    private(set) var isCapturing = false
    private var activeOCRTask: Task<Void, Never>?
    private var ocrProgressHintTask: Task<Void, Never>?
    private var activeOCRToken: UUID?
    private var activeOCRStage: OCRStage = .recognizing

    func startInteractiveCapture() {
        guard !isStarting, !isShowingSavePanel else { return }
        if isCapturing {
            cancelAll()
            return
        }
        guard ScreenCapturePermission.hasAccess else {
            _ = ScreenCapturePermission.requestAccess()
            PermissionGuide.present { [weak self] in
                self?.startInteractiveCapture()
            }
            return
        }

        isStarting = true
        let initialMouse = NSEvent.mouseLocation
        Task { @MainActor in
            do {
                let snapshots = try await ScreenCapturer.captureAllDisplays()
                presentInteractiveSessions(snapshots: snapshots, initialMouse: initialMouse)
                isStarting = false
            } catch {
                isStarting = false
                handleCaptureError(error, onRetry: startInteractiveCapture)
            }
        }
    }

    func startCurrentScreenCapture() {
        guard !isStarting, !isShowingSavePanel else { return }
        if isCapturing {
            cancelAll()
        }
        guard ScreenCapturePermission.hasAccess else {
            _ = ScreenCapturePermission.requestAccess()
            PermissionGuide.present { [weak self] in
                self?.startCurrentScreenCapture()
            }
            return
        }

        isStarting = true
        // Capture mouse location immediately at command trigger time.
        let triggerMouse = NSEvent.mouseLocation
        Task { @MainActor in
            do {
                let snapshot = try await ScreenCapturer.captureDisplay(containing: triggerMouse)
                presentFullScreenEditingSession(snapshot: snapshot)
                isStarting = false
            } catch {
                isStarting = false
                handleCaptureError(error, onRetry: startCurrentScreenCapture)
            }
        }
    }

    func cancelAll() {
        cancelActiveOCR(clearProgressBanner: false)
        isCapturing = false
        for entry in activeSessions {
            entry.window.orderOut(nil)
            entry.window.close()
        }
        activeSessions.removeAll()
        NSCursor.arrow.set()
    }

    // MARK: - Session Presentation

    private func presentInteractiveSessions(snapshots: [DisplaySnapshot], initialMouse: CGPoint) {
        cancelAll()
        isCapturing = true
        NSApp.activate(ignoringOtherApps: true)

        for snapshot in snapshots {
            let entry = makeSessionEntry(snapshot: snapshot, preselectedFullScreen: false)
            activeSessions.append(entry)
            entry.window.orderFrontRegardless()
        }

        if let initial = activeSessions.first(where: { $0.snapshot.screenFrame.contains(initialMouse) }) ?? activeSessions.first {
            initial.window.makeKeyAndOrderFront(nil)
            initial.window.makeFirstResponder(initial.canvas)
            initial.canvas.updateHoverAtGlobalMouse(initialMouse)
        }
    }

    private func presentFullScreenEditingSession(snapshot: DisplaySnapshot) {
        cancelAll()
        isCapturing = true
        NSApp.activate(ignoringOtherApps: true)

        let entry = makeSessionEntry(snapshot: snapshot, preselectedFullScreen: true)
        activeSessions.append(entry)
        entry.window.makeKeyAndOrderFront(nil)
        entry.window.makeFirstResponder(entry.canvas)
    }

    private func makeSessionEntry(snapshot: DisplaySnapshot, preselectedFullScreen: Bool) -> ActiveDisplaySession {
        let state = CaptureSessionState()
        if preselectedFullScreen {
            state.enterEditing(with: CGRect(origin: .zero, size: snapshot.displaySize))
        }
        let effectCache = EffectImageCache(baseImage: snapshot.cgImage, displayScale: snapshot.backingScaleFactor)
        let window = OverlayWindow(contentRect: snapshot.screenFrame)

        let actions = OverlayCanvasActions(
            onHoverEnteredDisplay: { [weak self] displayID in
                self?.clearSiblingHover(except: displayID)
            },
            onSelectionLocked: { [weak self] displayID in
                self?.lockToDisplay(displayID)
            },
            onCopyImage: { [weak self] displayID in
                self?.performCopyImage(displayID: displayID)
            },
            onSavePNG: { [weak self] displayID in
                self?.performSavePNG(displayID: displayID)
            },
            onCopyOCRText: { [weak self] displayID in
                self?.performCopyOCRText(displayID: displayID)
            },
            onCancelOCR: { [weak self] _ in
                self?.cancelActiveOCR(clearProgressBanner: true)
            },
            onSessionContentMutated: { [weak self] _ in
                self?.sessionContentMutated()
            },
            onCancel: { [weak self] in
                self?.cancelAll()
            }
        )

        let canvas = OverlayCanvasView(
            frame: NSRect(origin: .zero, size: snapshot.screenFrame.size),
            snapshot: snapshot,
            effectCache: effectCache,
            session: state,
            actions: actions
        )
        window.contentView = canvas

        return ActiveDisplaySession(
            snapshot: snapshot,
            effectCache: effectCache,
            window: window,
            canvas: canvas,
            state: state
        )
    }

    private func clearSiblingHover(except displayID: CGDirectDisplayID) {
        for entry in activeSessions where entry.snapshot.displayID != displayID {
            if entry.state.phase == .selecting && entry.state.hoveredWindowRect != nil {
                entry.state.hoveredWindowRect = nil
                entry.canvas.needsDisplay = true
            }
        }
    }

    private func lockToDisplay(_ displayID: CGDirectDisplayID) {
        for entry in activeSessions where entry.snapshot.displayID != displayID {
            entry.state.hoveredWindowRect = nil
            entry.state.phase = .selecting
            entry.window.ignoresMouseEvents = true
            entry.canvas.needsDisplay = true
        }
        if let active = activeSessions.first(where: { $0.snapshot.displayID == displayID }) {
            active.window.makeKeyAndOrderFront(nil)
            active.window.makeFirstResponder(active.canvas)
        }
    }

    // MARK: - Delivery Actions

    private func entry(for displayID: CGDirectDisplayID) -> ActiveDisplaySession? {
        activeSessions.first { $0.snapshot.displayID == displayID }
    }

    private func performCopyImage(displayID: CGDirectDisplayID) {
        guard !isShowingSavePanel, let entry = entry(for: displayID) else { return }
        cancelActiveOCR(clearProgressBanner: true)
        entry.canvas.commitActiveTextEditing()
        guard let image = AnnotationRenderer.renderCompositeImage(
            baseImage: entry.snapshot.cgImage,
            displaySize: entry.snapshot.displaySize,
            selectionRect: entry.state.selectionRect,
            annotations: entry.state.annotations,
            effectCache: entry.effectCache
        ) else {
            entry.state.statusMessage = StatusBanner(message: String(localized: "生成图片失败，请重试"), isError: true, retryAction: .copyImage)
            entry.canvas.refreshToolbarLayout()
            return
        }

        do {
            try DeliveryService.copyImage(image, backingScale: entry.snapshot.backingScaleFactor)
            let screen = screenForDisplay(displayID)
            cancelAll()
            ToastHUD.show(String(localized: "已复制图片"), on: screen)
        } catch {
            entry.state.statusMessage = StatusBanner(message: error.localizedDescription, isError: true, retryAction: .copyImage)
            entry.canvas.refreshToolbarLayout()
        }
    }

    private func performSavePNG(displayID: CGDirectDisplayID) {
        guard !isShowingSavePanel, let entry = entry(for: displayID) else { return }
        cancelActiveOCR(clearProgressBanner: true)
        entry.canvas.commitActiveTextEditing()

        guard let image = AnnotationRenderer.renderCompositeImage(
            baseImage: entry.snapshot.cgImage,
            displaySize: entry.snapshot.displaySize,
            selectionRect: entry.state.selectionRect,
            annotations: entry.state.annotations,
            effectCache: entry.effectCache
        ) else {
            entry.state.statusMessage = StatusBanner(message: String(localized: "生成图片失败，请重试"), isError: true, retryAction: .savePNG)
            entry.canvas.refreshToolbarLayout()
            return
        }

        // Lower overlay windows temporarily so the system NSSavePanel sits cleanly on top.
        for item in activeSessions {
            item.window.level = .normal
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = DeliveryService.suggestedPNGFilename()
        panel.title = String(localized: "保存截图为 PNG")

        NSApp.activate(ignoringOtherApps: true)
        isShowingSavePanel = true
        defer { isShowingSavePanel = false }
        let response = panel.runModal()

        guard response == .OK, let destination = panel.url else {
            // Cancelled: stay in editing mode with selection and annotations preserved.
            for item in activeSessions {
                item.window.level = .screenSaver
            }
            entry.window.makeKeyAndOrderFront(nil)
            entry.window.makeFirstResponder(entry.canvas)
            return
        }

        do {
            try DeliveryService.savePNG(image, backingScale: entry.snapshot.backingScaleFactor, to: destination)
            let screen = screenForDisplay(displayID)
            cancelAll()
            ToastHUD.show(String(localized: "已保存 PNG"), on: screen)
        } catch {
            for item in activeSessions {
                item.window.level = .screenSaver
            }
            entry.window.makeKeyAndOrderFront(nil)
            entry.window.makeFirstResponder(entry.canvas)
            entry.state.statusMessage = StatusBanner(message: error.localizedDescription, isError: true, retryAction: .savePNG)
            entry.canvas.refreshToolbarLayout()
        }
    }

    private func performCopyOCRText(displayID: CGDirectDisplayID) {
        guard !isShowingSavePanel, let entry = entry(for: displayID), !entry.state.isRunningOCR else { return }
        entry.canvas.commitActiveTextEditing()

        let state = entry.state
        let selectionRect = state.selectionRect
        let annotations = state.annotations
        guard let image = AnnotationRenderer.renderCompositeImage(
            baseImage: entry.snapshot.cgImage,
            displaySize: entry.snapshot.displaySize,
            selectionRect: selectionRect,
            annotations: annotations,
            effectCache: entry.effectCache
        ) else {
            entry.state.statusMessage = StatusBanner(message: String(localized: "无法准备识别区域，请重试"), isError: true, retryAction: .ocr)
            entry.canvas.refreshToolbarLayout()
            return
        }

        let token = UUID()
        activeOCRToken = token
        activeOCRStage = .recognizing
        state.isRunningOCR = true
        state.statusMessage = nil
        entry.canvas.refreshToolbarLayout()

        ocrProgressHintTask?.cancel()
        ocrProgressHintTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, self.activeOCRToken == token else { return }
            guard let currentEntry = self.entry(for: displayID), currentEntry.state === state else { return }
            state.statusMessage = self.ocrProgressBanner(for: self.activeOCRStage)
            currentEntry.canvas.refreshToolbarLayout()
        }

        let task = Task { @MainActor in
            // The stage callback is @Sendable and runs off the main actor. Hop back without
            // capturing this MainActor coordinator in that closure.
            let result = await OCRService.recognize(image) { stage in
                Task { @MainActor in
                    CaptureCoordinator.shared.updateOCRStage(stage, token: token, displayID: displayID)
                }
            }
            self.finishOCR(
                result,
                token: token,
                displayID: displayID,
                state: state,
                selectionRect: selectionRect,
                annotations: annotations
            )
        }
        activeOCRTask = task
    }

    private func finishOCR(
        _ result: OCRResult,
        token: UUID,
        displayID: CGDirectDisplayID,
        state: CaptureSessionState,
        selectionRect: CGRect,
        annotations: [Annotation]
    ) {
        ocrProgressHintTask?.cancel()
        ocrProgressHintTask = nil
        guard activeOCRToken == token else { return }
        activeOCRToken = nil
        activeOCRTask = nil
        activeOCRStage = .recognizing
        guard let currentEntry = entry(for: displayID), currentEntry.state === state else { return }
        state.isRunningOCR = false

        guard state.selectionRect == selectionRect, state.annotations == annotations, !state.isEditingText,
              state.draftAnnotation == nil else {
            state.statusMessage = StatusBanner(
                message: String(localized: "截图已修改，请重新识别"),
                isError: false,
                retryAction: .ocr
            )
            currentEntry.canvas.refreshToolbarLayout()
            return
        }

        switch result {
        case .text(let text):
            do {
                try DeliveryService.copyText(text)
                let screen = screenForDisplay(displayID)
                cancelAll()
                ToastHUD.show(String(localized: "已复制文字"), on: screen)
            } catch {
                state.statusMessage = StatusBanner(
                    message: error.localizedDescription,
                    isError: true,
                    retryAction: .ocr
                )
                currentEntry.canvas.refreshToolbarLayout()
            }
        case .noTextFound:
            state.statusMessage = StatusBanner(
                message: String(localized: "未识别到文字，可调整选区后重试"),
                isError: true,
                retryAction: .ocr
            )
            currentEntry.canvas.refreshToolbarLayout()
        case .cancelled:
            if state.statusMessage?.isProgress == true {
                state.statusMessage = nil
                currentEntry.canvas.refreshToolbarLayout()
            }
        case .failed(.timedOut):
            state.statusMessage = StatusBanner(
                message: String(localized: "文字识别超时，请重试"),
                isError: true,
                retryAction: .ocr
            )
            currentEntry.canvas.refreshToolbarLayout()
        case .failed(.engineFailed):
            state.statusMessage = StatusBanner(
                message: String(localized: "系统文字识别暂不可用，请重试"),
                isError: true,
                retryAction: .ocr
            )
            currentEntry.canvas.refreshToolbarLayout()
        }
    }

    private func updateOCRStage(_ stage: OCRStage, token: UUID, displayID: CGDirectDisplayID) {
        guard activeOCRToken == token else { return }
        activeOCRStage = stage
        guard let currentEntry = entry(for: displayID) else { return }
        guard currentEntry.state.statusMessage?.isProgress == true else { return }
        currentEntry.state.statusMessage = ocrProgressBanner(for: stage)
        currentEntry.canvas.refreshToolbarLayout()
    }

    private func ocrProgressBanner(for stage: OCRStage) -> StatusBanner {
        let message: String
        switch stage {
        case .recognizing:
            message = String(localized: "正在识别文字…")
        case .retryingFallback:
            message = String(localized: "识别较慢，正在切换引擎重试…")
        }
        return StatusBanner(message: message, isError: false, isProgress: true, canCancelOCR: true)
    }

    private func sessionContentMutated() {
        guard activeOCRToken != nil else { return }
        cancelActiveOCR(clearProgressBanner: true)
    }

    private func cancelActiveOCR(clearProgressBanner: Bool) {
        activeOCRTask?.cancel()
        activeOCRTask = nil
        ocrProgressHintTask?.cancel()
        ocrProgressHintTask = nil
        activeOCRToken = nil
        activeOCRStage = .recognizing
        for entry in activeSessions {
            let progressVisible = entry.state.statusMessage?.isProgress == true || entry.state.statusMessage?.canCancelOCR == true
            let wasRunning = entry.state.isRunningOCR
            if wasRunning {
                entry.state.isRunningOCR = false
            }
            if clearProgressBanner, progressVisible {
                entry.state.statusMessage = nil
            }
            if wasRunning || (clearProgressBanner && progressVisible) {
                entry.canvas.refreshToolbarLayout()
            }
        }
    }

    private func screenForDisplay(_ displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }
    }

    private func handleCaptureError(_ error: Error, onRetry: @escaping @MainActor () -> Void) {
        if !ScreenCapturePermission.hasAccess {
            PermissionGuide.present(onRetry: onRetry)
            return
        }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = String(localized: "无法开始截图")
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "重试"))
        alert.addButton(withTitle: String(localized: "取消"))
        if alert.runModal() == .alertFirstButtonReturn {
            onRetry()
        }
    }
}
