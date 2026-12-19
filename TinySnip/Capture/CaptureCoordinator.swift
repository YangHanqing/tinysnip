import AppKit
import SwiftUI

enum CaptureOverlayRecovery: Equatable {
    case retake
    case keepEditor(dropping: Set<CGDirectDisplayID>)

    static func evaluate(
        captured: [CaptureDisplay], editingID: CGDirectDisplayID?, current: [CaptureDisplay]
    ) -> Self {
        guard let editingID,
              let editing = captured.first(where: { $0.id == editingID }),
              current.contains(editing) else { return .retake }
        return .keepEditor(dropping: Set(captured.filter { !current.contains($0) }.map(\.id)))
    }
}

@MainActor
final class CaptureCoordinator {
    static let shared = CaptureCoordinator()

    private struct ActiveDisplaySession {
        let snapshot: DisplaySnapshot
        let window: OverlayWindow
        let canvas: OverlayCanvasView
        let state: CaptureSessionState
    }

    private var activeSessions: [ActiveDisplaySession] = []
    private let captureStartup = CaptureStartup<DisplayCaptureResult>()
    private var isShowingCaptureAlert = false
    private var isShowingSavePanel = false
    private weak var currentSavePanel: NSSavePanel?
    private(set) var isCapturing = false
    private var activeOCRTask: Task<Void, Never>?
    private var ocrProgressHintTask: Task<Void, Never>?
    private var activeOCRToken: UUID?
    private var activeOCRStage: OCRStage = .recognizing

    private init() {
        // The coordinator is a singleton; these observers intentionally live for
        // the app's lifetime. Delivery on the main queue also covers AppKit modals.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcilePresentedDisplays() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcilePresentedDisplays() }
        }
    }

    private func reconcilePresentedDisplays() {
        guard !activeSessions.isEmpty else { return }
        let captured = activeSessions.map {
            CaptureDisplay(id: $0.snapshot.displayID, frame: $0.snapshot.screenFrame, scale: $0.snapshot.backingScaleFactor)
        }
        let editingID = activeSessions.first(where: { $0.state.phase == .editing })?.snapshot.displayID
        let current = ScreenCapturer.system.layout().displays
        switch CaptureOverlayRecovery.evaluate(captured: captured, editingID: editingID, current: current) {
        case .retake:
            cancelAll()
            if let panel = currentSavePanel, NSApp.modalWindow === panel {
                NSApp.abortModal()
                panel.orderOut(nil)
            }
            ToastHUD.showCaptureNotice(
                ScreenCaptureError.displayLayoutChanged.localizedDescription,
                on: NSScreen.main ?? NSScreen.screens.first
            )
        case .keepEditor(let dropping):
            for entry in activeSessions where dropping.contains(entry.snapshot.displayID) {
                entry.window.orderOut(nil)
                entry.window.close()
            }
            activeSessions.removeAll { dropping.contains($0.snapshot.displayID) }
        }
    }

    func startInteractiveCapture() {
        startCapture(currentScreen: false)
    }

    func startCurrentScreenCapture() {
        startCapture(currentScreen: true)
    }

    private func startCapture(currentScreen: Bool) {
        ToastHUD.dismiss()
        guard !isShowingSavePanel, !isShowingCaptureAlert else { return }
        if captureStartup.isStarting {
            captureStartup.cancel()
            return
        }
        if isCapturing {
            cancelAll()
            if !currentScreen { return }
        }

        let triggerMouse = NSEvent.mouseLocation
        let adapter = ScreenCapturer.system
        let onRetry: @MainActor () -> Void = { [weak self] in self?.startCapture(currentScreen: currentScreen) }

        do {
            let request = try ScreenCapturer.prepare(point: currentScreen ? triggerMouse : nil, using: adapter)
            if !ScreenCapturePermission.hasAccess {
                isShowingCaptureAlert = true
                _ = ScreenCapturePermission.requestAccess()
                isShowingCaptureAlert = false
                guard ScreenCapturePermission.hasAccess else {
                    handleCaptureError(ScreenCaptureError.permissionDenied, onRetry: onRetry)
                    return
                }
            }

            try captureStartup.start({
                try await ScreenCapturer.capture(request, using: adapter)
            }, completion: { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let captured):
                    guard adapter.layout() == request.layout else {
                        self.handleCaptureError(ScreenCaptureError.displayLayoutChanged, onRetry: onRetry)
                        return
                    }
                    if currentScreen {
                        guard let snapshot = captured.snapshots.first else { return }
                        self.presentFullScreenEditingSession(snapshot: snapshot)
                    } else {
                        self.presentInteractiveSessions(snapshots: captured.snapshots, initialMouse: triggerMouse)
                        if captured.missedDisplayCount > 0, let visible = captured.snapshots.first {
                            ToastHUD.showCaptureNotice(
                                String(localized: "部分显示器未能截图，可继续使用已捕获的屏幕。"),
                                on: self.screenForDisplay(visible.displayID)
                            )
                        }
                    }
                case .failure(let error):
                    self.handleCaptureError(error, onRetry: onRetry)
                }
            })
        } catch {
            handleCaptureError(error, onRetry: onRetry)
        }
    }

    func cancelAll() {
        captureStartup.cancel()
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
            initial.canvas.refreshCursorForCurrentMouse()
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
        entry.canvas.refreshCursorForCurrentMouse()
    }

    private func makeSessionEntry(snapshot: DisplaySnapshot, preselectedFullScreen: Bool) -> ActiveDisplaySession {
        let settings = AppSettings.shared
        let state = CaptureSessionState(
            redactStyle: settings.redactStyle,
            redactLevel: settings.redactLevel,
            redactTextOnly: settings.redactTextOnly,
            onRedactPreferenceChanged: { style, level in
                settings.redactStyle = style
                settings.redactLevel = level
            },
            onRedactTextOnlyChanged: { textOnly in
                settings.redactTextOnly = textOnly
            }
        )
        if preselectedFullScreen {
            state.enterEditing(with: CGRect(origin: .zero, size: snapshot.displaySize))
        }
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
            onRedactText: { [weak self] displayID, region in
                self?.performRedactText(displayID: displayID, region: region)
            },
            onCancelOCR: { [weak self] _ in
                self?.cancelActiveOCR(clearProgressBanner: true)
            },
            onSessionContentMutated: { [weak self] _ in
                self?.sessionContentMutated()
            },
            onInactiveDisplayClick: { [weak self] in
                self?.focusEditingDisplay()
            },
            onCancel: { [weak self] in
                self?.cancelAll()
            }
        )

        let canvas = OverlayCanvasView(
            frame: NSRect(origin: .zero, size: snapshot.screenFrame.size),
            snapshot: snapshot,
            session: state,
            actions: actions
        )
        window.contentView = canvas

        return ActiveDisplaySession(
            snapshot: snapshot,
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
            // Keep the window in the hit-test chain. ignoresMouseEvents would pass clicks
            // through the frozen overlay into the apps underneath.
            entry.window.ignoresMouseEvents = false
            entry.canvas.setInteractionLocked(true)
            entry.canvas.needsDisplay = true
        }
        focusEditingDisplay()
    }

    private func focusEditingDisplay() {
        guard let active = activeSessions.first(where: { $0.state.phase == .editing }) else { return }
        active.window.ignoresMouseEvents = false
        active.canvas.setInteractionLocked(false)
        active.window.makeKeyAndOrderFront(nil)
        active.canvas.restoreFirstResponder()
    }

    // MARK: - Delivery Actions

    private func entry(for displayID: CGDirectDisplayID) -> ActiveDisplaySession? {
        activeSessions.first { $0.snapshot.displayID == displayID }
    }

    private func allowImageDelivery(_ entry: ActiveDisplaySession) -> Bool {
        reconcilePresentedDisplays()
        guard self.entry(for: entry.snapshot.displayID)?.window === entry.window else { return false }
        guard entry.state.imageDeliveryBlockedByRedaction else { return true }
        entry.canvas.refreshToolbarLayout()
        return false
    }

    private func performCopyImage(displayID: CGDirectDisplayID) {
        guard !isShowingSavePanel, let entry = entry(for: displayID), allowImageDelivery(entry) else { return }
        cancelActiveOCR(clearProgressBanner: true)
        entry.canvas.commitActiveTextEditing()
        guard let image = AnnotationRenderer.renderCompositeImage(
            baseImage: entry.snapshot.cgImage,
            displaySize: entry.snapshot.displaySize,
            selectionRect: entry.state.selectionRect,
            annotations: entry.state.annotations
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
        guard !isShowingSavePanel, let entry = entry(for: displayID), allowImageDelivery(entry) else { return }
        cancelActiveOCR(clearProgressBanner: true)
        entry.canvas.commitActiveTextEditing()

        guard let image = AnnotationRenderer.renderCompositeImage(
            baseImage: entry.snapshot.cgImage,
            displaySize: entry.snapshot.displaySize,
            selectionRect: entry.state.selectionRect,
            annotations: entry.state.annotations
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
        currentSavePanel = panel
        defer {
            currentSavePanel = nil
            isShowingSavePanel = false
        }
        let response = panel.runModal()

        // A display notification can end this session inside runModal. Also
        // check geometry now in case the modal run loop deferred delivery.
        guard self.entry(for: displayID)?.window === entry.window else { return }
        reconcilePresentedDisplays()
        guard self.entry(for: displayID)?.window === entry.window else { return }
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
        guard !isShowingSavePanel, let entry = entry(for: displayID), !entry.state.isBusyWithOCR,
              allowImageDelivery(entry) else { return }
        entry.canvas.commitActiveTextEditing()

        let state = entry.state
        let selectionRect = state.selectionRect
        let annotations = state.annotations
        guard let image = AnnotationRenderer.renderCompositeImage(
            baseImage: entry.snapshot.cgImage,
            displaySize: entry.snapshot.displaySize,
            selectionRect: selectionRect,
            annotations: annotations
        ) else {
            entry.state.statusMessage = StatusBanner(message: String(localized: "无法准备识别区域，请重试"), isError: true, retryAction: .ocr)
            entry.canvas.refreshToolbarLayout()
            return
        }

        let token = startOCRProgress(displayID: displayID, entry: entry, isRedactingText: false)
        let task = Task { @MainActor in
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

    private func performRedactText(displayID: CGDirectDisplayID, region: CGRect) {
        guard let entry = entry(for: displayID) else { return }
        guard !isShowingSavePanel, !entry.state.isBusyWithOCR else {
            entry.state.textRedactMarquee = nil
            entry.canvas.needsDisplay = true
            return
        }
        entry.canvas.commitActiveTextEditing()

        let state = entry.state
        let selectionRect = state.selectionRect
        // A retry uses the original display-space region; an edit or a second drag
        // cannot implicitly replace a previous unmet redaction intent.
        let target = state.textRedactRequestRect == region
            ? region : region.standardized.intersection(selectionRect.standardized)
        guard target.width >= 4, target.height >= 4, state.beginTextRedaction(in: target) else {
            state.textRedactMarquee = nil
            entry.canvas.needsDisplay = true
            entry.canvas.refreshToolbarLayout()
            return
        }

        let annotations = state.annotations
        let baseImage = entry.snapshot.cgImage
        let displaySize = entry.snapshot.displaySize
        let imagePixelSize = CGSize(width: baseImage.width, height: baseImage.height)
        let pixelRect = DisplayGeometry.localRectToPixelRect(
            target,
            displaySize: displaySize,
            imagePixelSize: imagePixelSize
        )
        guard pixelRect.width > 0, pixelRect.height > 0, let cropped = baseImage.cropping(to: pixelRect) else {
            state.textRedactMarquee = nil
            state.markTextRedactionUnresolved(String(localized: "无法准备打码区域；可重试或整块遮盖。"))
            entry.canvas.needsDisplay = true
            entry.canvas.refreshToolbarLayout()
            return
        }

        let scaleX = imagePixelSize.width / displaySize.width
        let scaleY = imagePixelSize.height / displaySize.height
        let croppedDisplayRect = CGRect(
            x: pixelRect.minX / scaleX,
            y: pixelRect.minY / scaleY,
            width: pixelRect.width / scaleX,
            height: pixelRect.height / scaleY
        )

        state.textRedactMarquee = target
        entry.canvas.needsDisplay = true

        let token = startOCRProgress(displayID: displayID, entry: entry, isRedactingText: true)
        let task = Task { @MainActor in
            let result = await OCRService.recognizeLines(cropped) { stage in
                Task { @MainActor in
                    CaptureCoordinator.shared.updateOCRStage(stage, token: token, displayID: displayID)
                }
            }
            self.finishRedactText(
                result,
                token: token,
                displayID: displayID,
                state: state,
                selectionRect: selectionRect,
                clipRect: target,
                croppedDisplayRect: croppedDisplayRect,
                annotations: annotations
            )
        }
        activeOCRTask = task
    }

    private func startOCRProgress(displayID: CGDirectDisplayID, entry: ActiveDisplaySession, isRedactingText: Bool) -> UUID {
        let state = entry.state
        let token = UUID()
        activeOCRToken = token
        activeOCRStage = .recognizing
        state.isRunningOCR = !isRedactingText
        state.isRedactingText = isRedactingText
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
        return token
    }

    private func consumeOCRCompletion(
        token: UUID,
        displayID: CGDirectDisplayID,
        state: CaptureSessionState,
        selectionRect: CGRect,
        annotations: [Annotation],
        retryAction: StatusRetryAction
    ) -> ActiveDisplaySession? {
        guard activeOCRToken == token else { return nil }
        ocrProgressHintTask?.cancel()
        ocrProgressHintTask = nil
        activeOCRToken = nil
        activeOCRTask = nil
        activeOCRStage = .recognizing
        guard let currentEntry = entry(for: displayID), currentEntry.state === state else { return nil }
        state.isRunningOCR = false
        state.isRedactingText = false
        if state.textRedactMarquee != nil {
            state.textRedactMarquee = nil
            currentEntry.canvas.needsDisplay = true
        }

        guard state.selectionRect == selectionRect, state.annotations == annotations, !state.isEditingText,
              state.draftAnnotation == nil else {
            if retryAction == .redactText {
                state.markTextRedactionUnresolved(String(localized: "截图已修改，未完成打码；可重试或整块遮盖。"))
            } else {
                state.statusMessage = StatusBanner(message: String(localized: "截图已修改，请重新识别"),
                                                   isError: false, retryAction: retryAction)
            }
            currentEntry.canvas.refreshToolbarLayout()
            return nil
        }
        return currentEntry
    }

    private func finishOCR(
        _ result: OCRResult,
        token: UUID,
        displayID: CGDirectDisplayID,
        state: CaptureSessionState,
        selectionRect: CGRect,
        annotations: [Annotation]
    ) {
        guard let currentEntry = consumeOCRCompletion(
            token: token,
            displayID: displayID,
            state: state,
            selectionRect: selectionRect,
            annotations: annotations,
            retryAction: .ocr
        ) else {
            return
        }

        switch result {
        case .text(let text):
            do {
                try DeliveryService.copyText(text)
                let screen = screenForDisplay(displayID)
                cancelAll()
                let showTranslate: Bool = if #available(macOS 15.0, *) {
                    true
                } else {
                    AppSettings.shared.hasAIEndpointAndModel
                }
                ToastHUD.showOCRResult(
                    on: screen,
                    showTranslate: showTranslate,
                    onEdit: {
                        OCRResultWindowController.shared.present(text: text, initialMode: .edit, on: screen)
                    },
                    onTranslate: {
                        OCRResultWindowController.shared.present(text: text, initialMode: .translate, on: screen)
                    }
                )
            } catch {
                state.statusMessage = StatusBanner(
                    message: error.localizedDescription,
                    isError: true,
                    retryAction: .ocr
                )
                currentEntry.canvas.refreshToolbarLayout()
            }
        case .noTextFound:
            showOCRNoTextBanner(state: state, canvas: currentEntry.canvas, retryAction: .ocr)
        case .cancelled:
            clearProgressBannerIfNeeded(state: state, canvas: currentEntry.canvas)
        case .failed(let error):
            showOCRErrorBanner(error, state: state, canvas: currentEntry.canvas, retryAction: .ocr)
        }
    }

    private func finishRedactText(
        _ result: OCRLinesResult,
        token: UUID,
        displayID: CGDirectDisplayID,
        state: CaptureSessionState,
        selectionRect: CGRect,
        clipRect: CGRect,
        croppedDisplayRect: CGRect,
        annotations: [Annotation]
    ) {
        guard let currentEntry = consumeOCRCompletion(
            token: token,
            displayID: displayID,
            state: state,
            selectionRect: selectionRect,
            annotations: annotations,
            retryAction: .redactText
        ) else {
            return
        }

        switch result {
        case .lines(let lines):
            let existingRedactions = state.annotations.compactMap { annotation -> CGRect? in
                guard case let .redact(_, _, rect) = annotation.kind else { return nil }
                return rect
            }
            let plan = OCRService.textRedactionPlan(
                from: lines,
                croppedDisplayRect: croppedDisplayRect,
                selectionRect: clipRect,
                existingRedactions: existingRedactions
            )
            if plan.coversRecognizedLines {
                let newAnnotations = plan.rects.map {
                    Annotation(kind: .redact(
                        style: state.selectedRedactStyle,
                        level: state.selectedRedactLevel,
                        rect: $0
                    ))
                }
                state.completeTextRedaction(with: newAnnotations)
                currentEntry.canvas.needsDisplay = true
            } else {
                state.markTextRedactionUnresolved(String(localized: "部分文字无法可靠遮盖；可重试或整块遮盖。"))
            }
        case .noTextFound:
            state.markTextRedactionUnresolved(String(localized: "未识别到文字；可重试或整块遮盖。"))
        case .cancelled:
            state.markTextRedactionUnresolved(String(localized: "识别已取消，尚未打码；可重试或整块遮盖。"))
        case .failed:
            state.markTextRedactionUnresolved(String(localized: "未完成文字打码；可重试或整块遮盖。"))
        }
        currentEntry.canvas.refreshToolbarLayout()
    }

    private func showOCRNoTextBanner(state: CaptureSessionState, canvas: OverlayCanvasView, retryAction: StatusRetryAction) {
        state.statusMessage = StatusBanner(
            message: String(localized: "未识别到文字，可调整选区后重试"),
            isError: true,
            retryAction: retryAction
        )
        canvas.refreshToolbarLayout()
    }

    private func clearProgressBannerIfNeeded(state: CaptureSessionState, canvas: OverlayCanvasView) {
        if state.statusMessage?.isProgress == true {
            state.statusMessage = nil
            canvas.refreshToolbarLayout()
        }
    }

    private func showOCRErrorBanner(
        _ error: OCRError,
        state: CaptureSessionState,
        canvas: OverlayCanvasView,
        retryAction: StatusRetryAction
    ) {
        let message: String = switch error {
        case .timedOut:
            String(localized: "文字识别超时，请重试")
        case .engineFailed:
            String(localized: "系统文字识别暂不可用，请重试")
        }
        state.statusMessage = StatusBanner(message: message, isError: true, retryAction: retryAction)
        canvas.refreshToolbarLayout()
    }

    private func updateOCRStage(_ stage: OCRStage, token: UUID, displayID: CGDirectDisplayID) {
        guard activeOCRToken == token else { return }
        activeOCRStage = stage
        guard let currentEntry = entry(for: displayID) else { return }
        guard currentEntry.state.visibleStatusBanner?.isProgress == true else { return }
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
            let wasRunning = entry.state.isBusyWithOCR
            if entry.state.isRunningOCR {
                entry.state.isRunningOCR = false
            }
            if entry.state.isRedactingText {
                entry.state.isRedactingText = false
                entry.state.markTextRedactionUnresolved(String(localized: "识别已取消，尚未打码；可重试或整块遮盖。"))
            }
            if entry.state.textRedactMarquee != nil {
                entry.state.textRedactMarquee = nil
                entry.canvas.needsDisplay = true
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
        guard !isShowingCaptureAlert else { return }
        isShowingCaptureAlert = true
        var permissionDenied = !ScreenCapturePermission.hasAccess
        if let captureError = error as? ScreenCaptureError, case .permissionDenied = captureError {
            permissionDenied = true
        }

        var retry = false
        if permissionDenied {
            PermissionGuide.present { retry = true }
        } else {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = String(localized: "无法开始截图")
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.addButton(withTitle: String(localized: "重试"))
            alert.addButton(withTitle: String(localized: "取消"))
            retry = alert.runModal() == .alertFirstButtonReturn
        }
        isShowingCaptureAlert = false
        if retry { onRetry() }
    }
}
