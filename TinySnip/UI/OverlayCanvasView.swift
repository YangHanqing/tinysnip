import AppKit
import Carbon.HIToolbox
import SwiftUI

enum OverlayCanvasCursor: Equatable {
    case arrow
    case crosshair
    case iBeam
    case openHand

    var nsCursor: NSCursor {
        switch self {
        case .arrow: .arrow
        case .crosshair: .crosshair
        case .iBeam: .iBeam
        case .openHand: .openHand
        }
    }
}

struct OverlayCanvasActions {
    let onHoverEnteredDisplay: (CGDirectDisplayID) -> Void
    let onSelectionLocked: (CGDirectDisplayID) -> Void
    let onCopyImage: (CGDirectDisplayID) -> Void
    let onSavePNG: (CGDirectDisplayID) -> Void
    let onCopyOCRText: (CGDirectDisplayID) -> Void
    let onRedactText: (CGDirectDisplayID, CGRect) -> Void
    let onCancelOCR: (CGDirectDisplayID) -> Void
    let onSessionContentMutated: (CGDirectDisplayID) -> Void
    let onInactiveDisplayClick: () -> Void
    let onCancel: () -> Void
}

@MainActor
final class OverlayCanvasView: NSView {
    private enum HandlePosition: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }

    private enum DragMode {
        case selectingRegion(start: CGPoint)
        case movingSelection(start: CGPoint, initialRect: CGRect)
        case resizingSelection(handle: HandlePosition, initialRect: CGRect)
        case movingAnnotation(id: UUID, lastPoint: CGPoint, snapshotPushed: Bool)
        case pendingDraw(tool: AnnotationTool, start: CGPoint, hitAnnotationID: UUID?)
        case drawing(tool: AnnotationTool, start: CGPoint, points: [CGPoint])
    }

    private let snapshot: DisplaySnapshot
    private let session: CaptureSessionState
    private let actions: OverlayCanvasActions

    private var mainToolbarHost: NSHostingView<OverlayToolbarView>!
    private var accessoryToolbarHost: NSHostingView<OverlayToolbarView>!
    private var isConfirmingRedactionDiscard = false
    private var dragMode: DragMode?
    private var activeTextView: InlineAnnotationTextView?
    private var activeTextID: UUID?
    private var activeTextIsNew = false
    private var activeTextOriginalText = ""
    private var trackingArea: NSTrackingArea?
    /// Set on displays other than the one that owns the selection. Pointer events are swallowed.
    private var interactionLocked = false

    private let accentColor = NSColor(srgbRed: 0.06, green: 0.72, blue: 0.48, alpha: 1)

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(
        frame frameRect: NSRect,
        snapshot: DisplaySnapshot,
        session: CaptureSessionState,
        actions: OverlayCanvasActions
    ) {
        self.snapshot = snapshot
        self.session = session
        self.actions = actions
        super.init(frame: frameRect)
        setupToolbarHost()
        refreshToolbarLayout()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupToolbarHost() {
        func makeHost(_ part: OverlayToolbarView.Part) -> NSHostingView<OverlayToolbarView> {
            let host = NSHostingView(rootView: makeToolbarView(part: part))
            // Frame each visible bar ourselves, without constraints that resize its siblings.
            host.sizingOptions = [.intrinsicContentSize]
            host.isHidden = true
            addSubview(host)
            return host
        }
        accessoryToolbarHost = makeHost(.accessories(above: false))
        mainToolbarHost = makeHost(.main)
    }

    private func makeToolbarView(
        part: OverlayToolbarView.Part,
        maximumWidth: CGFloat? = nil,
        maximumAccessoryHeight: CGFloat? = nil
    ) -> OverlayToolbarView {
        OverlayToolbarView(
            session: session,
            part: part,
            maximumWidth: maximumWidth,
            maximumAccessoryHeight: maximumAccessoryHeight,
            isConfirmingDiscard: isConfirmingRedactionDiscard,
            onCopyText: { [weak self] in
                guard let self else { return }
                self.actions.onCopyOCRText(self.snapshot.displayID)
            },
            onSavePNG: { [weak self] in
                guard let self else { return }
                self.actions.onSavePNG(self.snapshot.displayID)
            },
            onCancel: { [weak self] in
                self?.actions.onCancel()
            },
            onCopyImage: { [weak self] in
                guard let self else { return }
                self.actions.onCopyImage(self.snapshot.displayID)
            },
            onCancelOCR: { [weak self] in
                guard let self else { return }
                self.actions.onCancelOCR(self.snapshot.displayID)
            },
            onContentMutated: { [weak self] in
                guard let self else { return }
                self.noteSessionContentMutated()
                self.needsDisplay = true
            },
            onRetryAction: { [weak self] retry in
                guard let self else { return }
                switch retry {
                case .ocr: self.actions.onCopyOCRText(self.snapshot.displayID)
                case .redactText:
                    if let rect = self.session.textRedactRequestRect {
                        self.actions.onRedactText(self.snapshot.displayID, rect)
                    }
                case .copyImage: self.actions.onCopyImage(self.snapshot.displayID)
                case .savePNG: self.actions.onSavePNG(self.snapshot.displayID)
                case .discardTextRedaction:
                    guard self.isConfirmingRedactionDiscard else { return }
                    fallthrough
                case .coverTextRedactionRegion:
                    if self.session.resolveTextRedaction(retry) {
                        self.needsDisplay = true
                        self.refreshToolbarLayout()
                    }
                }
            },
            onLayoutChange: { [weak self] in
                self?.refreshToolbarLayout()
            },
            onDiscardConfirmationChange: { [weak self] confirming in
                guard let self else { return }
                self.isConfirmingRedactionDiscard = confirming
                self.refreshToolbarLayout()
            }
        )
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    func restoreFirstResponder() {
        window?.makeFirstResponder(activeTextView ?? self)
    }

    func setInteractionLocked(_ locked: Bool) {
        guard interactionLocked != locked else { return }
        interactionLocked = locked
        if locked {
            session.hoveredWindowRect = nil
            NSCursor.arrow.set()
            needsDisplay = true
        }
    }

    func updateHoverAtGlobalMouse(_ globalPoint: CGPoint) {
        guard session.phase == .selecting, snapshot.screenFrame.contains(globalPoint) else { return }
        let localX = globalPoint.x - snapshot.screenFrame.minX
        let localY = snapshot.screenFrame.maxY - globalPoint.y
        updateHover(at: CGPoint(x: localX, y: localY))
    }

    func refreshToolbarLayout() {
        guard let mainToolbarHost, let accessoryToolbarHost else { return }
        let maximumWidth = bounds.width - 20
        guard session.phase == .editing, maximumWidth > 0, bounds.height > 20 else {
            mainToolbarHost.isHidden = true
            accessoryToolbarHost.isHidden = true
            window?.invalidateCursorRects(for: self)
            refreshCursorForCurrentMouse()
            return
        }

        if mainToolbarHost.rootView.maximumWidth != maximumWidth {
            mainToolbarHost.rootView = makeToolbarView(part: .main, maximumWidth: maximumWidth)
        }
        mainToolbarHost.isHidden = false
        mainToolbarHost.layoutSubtreeIfNeeded()
        let ideal = mainToolbarHost.fittingSize
        let mainSize = CGSize(
            width: min(maximumWidth, ideal.width > 0 ? ideal.width : 425),
            height: min(bounds.height - 20, ideal.height > 0 ? ideal.height : 38)
        )
        let mainPlacement = ToolbarPositioner.computeLayout(
            selectionRect: session.selectionRect,
            screenBounds: bounds,
            containerSize: mainSize
        )
        mainToolbarHost.frame = CGRect(origin: mainPlacement.origin, size: mainSize)

        let banner = session.visibleStatusBanner
        if banner?.additionalActions.contains(.discardTextRedaction) != true {
            isConfirmingRedactionDiscard = false
        }
        if session.activeTool != nil || banner != nil {
            let accessoryWidth = min(maximumWidth, 480)
            accessoryToolbarHost.rootView = makeToolbarView(
                part: .accessories(above: mainPlacement.placedAbove), maximumWidth: accessoryWidth
            )
            accessoryToolbarHost.isHidden = false
            accessoryToolbarHost.layoutSubtreeIfNeeded()
            let size = accessoryToolbarHost.fittingSize
            if let placement = ToolbarPositioner.accessoryPlacement(
                mainFrame: mainToolbarHost.frame,
                accessorySize: size,
                preferAbove: mainPlacement.placedAbove,
                screenBounds: bounds
            ) {
                if placement.placedAbove != mainPlacement.placedAbove || placement.frame.height < size.height {
                    accessoryToolbarHost.rootView = makeToolbarView(
                        part: .accessories(above: placement.placedAbove),
                        maximumWidth: accessoryWidth,
                        maximumAccessoryHeight: placement.frame.height < size.height ? placement.frame.height : nil
                    )
                }
                accessoryToolbarHost.frame = placement.frame
            } else {
                accessoryToolbarHost.isHidden = true
            }
        } else {
            accessoryToolbarHost.isHidden = true
        }
        window?.invalidateCursorRects(for: self)
        refreshCursorForCurrentMouse()
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        // 1. Frozen display image
        AnnotationRenderer.drawCGImage(snapshot.cgImage, in: bounds, flippedContext: context)

        // 2. Active hole (selectionRect when editing, or hoveredWindowRect when selecting)
        let activeRect: CGRect?
        switch session.phase {
        case .selecting:
            activeRect = session.hoveredWindowRect
        case .editing:
            activeRect = session.selectionRect
        }

        // 3. Dimmed backdrop outside active region
        context.saveGState()
        context.setFillColor(NSColor.black.withAlphaComponent(0.42).cgColor)
        if let activeRect, activeRect.width >= 1, activeRect.height >= 1 {
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(activeRect)
            context.addPath(path)
            context.fillPath(using: .evenOdd)
        } else {
            context.fill(bounds)
        }
        context.restoreGState()

        // 4. Annotations clipped to selectionRect
        if session.phase == .editing, session.selectionRect.width >= 1, session.selectionRect.height >= 1 {
            context.saveGState()
            AnnotationRenderer.clipToExportSelection(
                selectionRect: session.selectionRect,
                in: context,
                displaySize: snapshot.displaySize,
                imagePixelSize: snapshot.pixelSize
            )
            var items = session.annotations
            if let editingID = activeTextID {
                items.removeAll { $0.id == editingID }
            }
            if let draft = session.draftAnnotation {
                items.append(draft)
            }
            AnnotationRenderer.drawAnnotations(
                items,
                in: context,
                displaySize: snapshot.displaySize,
                baseImage: snapshot.cgImage,
                visiblePixels: DisplayGeometry.localRectToPixelRect(
                    session.selectionRect, displaySize: snapshot.displaySize, imagePixelSize: snapshot.pixelSize
                )
            )

            // Selected annotation, plus every box from the redact operation the level picker edits.
            var highlightIDs = Set<UUID>()
            if let selectedID = session.selectedAnnotationID, selectedID != activeTextID {
                highlightIDs.insert(selectedID)
            }
            if session.activeTool == .redact {
                highlightIDs.formUnion(session.liveRedactTargetIDs)
            }
            if !highlightIDs.isEmpty {
                context.saveGState()
                context.setStrokeColor(accentColor.cgColor)
                context.setLineWidth(1.5)
                context.setLineDash(phase: 0, lengths: [5, 4])
                for annotation in session.annotations where highlightIDs.contains(annotation.id) {
                    context.stroke(annotation.boundingRect())
                }
                context.restoreGState()
            }
            context.restoreGState()
        }

        if session.phase == .editing,
           let marquee = session.textRedactMarquee?.standardized.intersection(session.selectionRect.standardized),
           marquee.width >= 1, marquee.height >= 1 {
            drawTextRedactMarquee(marquee, in: context)
        }

        // 5. Borders, handles, and HUD hints
        switch session.phase {
        case .selecting:
            if !interactionLocked, let hovered = session.hoveredWindowRect {
                drawSelectionBorder(hovered, color: accentColor, lineWidth: 2.0, in: context)
            }
            if !interactionLocked {
                drawSelectingHint(in: context)
            }
        case .editing:
            drawSelectionBorder(session.selectionRect, color: .white, lineWidth: 1.5, in: context)
            drawResizeHandles(around: session.selectionRect, in: context)
            drawDimensionBadge(for: session.selectionRect, in: context)
        }
    }

    private func drawTextRedactMarquee(_ rect: CGRect, in context: CGContext) {
        context.saveGState()
        context.setStrokeColor(accentColor.cgColor)
        context.setLineWidth(1.5)
        context.setLineDash(phase: 0, lengths: [5, 4])
        context.stroke(rect)
        context.restoreGState()
    }

    private func drawSelectionBorder(_ rect: CGRect, color: NSColor, lineWidth: CGFloat, in context: CGContext) {
        context.saveGState()
        context.setStrokeColor(NSColor.black.withAlphaComponent(0.35).cgColor)
        context.setLineWidth(lineWidth + 1.5)
        context.stroke(rect)
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.stroke(rect)
        context.restoreGState()
    }

    private func drawResizeHandles(around rect: CGRect, in context: CGContext) {
        let radius: CGFloat = 4.5
        context.saveGState()
        for handle in HandlePosition.allCases {
            let p = Self.point(for: handle, in: rect)
            let circle = CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)
            context.setFillColor(NSColor.white.cgColor)
            context.fillEllipse(in: circle)
            context.setStrokeColor(accentColor.cgColor)
            context.setLineWidth(1.5)
            context.strokeEllipse(in: circle)
        }
        context.restoreGState()
    }

    private func drawDimensionBadge(for rect: CGRect, in context: CGContext) {
        let pixelRect = DisplayGeometry.localRectToPixelRect(
            rect,
            displaySize: snapshot.displaySize,
            imagePixelSize: snapshot.pixelSize
        )
        let label = "\(Int(pixelRect.width)) × \(Int(pixelRect.height))"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let textSize = (label as NSString).size(withAttributes: attrs)
        let badgeSize = CGSize(width: ceil(textSize.width) + 14, height: ceil(textSize.height) + 8)
        let origin = ToolbarPositioner.dimensionBadgeOrigin(
            selectionRect: rect,
            screenBounds: bounds,
            badgeSize: badgeSize
        )
        let badgeRect = CGRect(origin: origin, size: badgeSize)

        context.saveGState()
        let path = CGPath(roundedRect: badgeRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        context.addPath(path)
        context.setFillColor(NSColor.black.withAlphaComponent(0.72).cgColor)
        context.fillPath()
        context.restoreGState()

        (label as NSString).draw(
            at: NSPoint(x: badgeRect.minX + 7, y: badgeRect.minY + 4),
            withAttributes: attrs
        )
    }

    private func drawSelectingHint(in context: CGContext) {
        let hint = String(localized: "拖动自由框选，或单击窗口选中 · Esc 取消")
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let textSize = (hint as NSString).size(withAttributes: attrs)
        let pillSize = CGSize(width: ceil(textSize.width) + 24, height: ceil(textSize.height) + 12)
        let pillRect = CGRect(
            x: bounds.midX - pillSize.width / 2,
            y: 28,
            width: pillSize.width,
            height: pillSize.height
        )
        context.saveGState()
        let path = CGPath(roundedRect: pillRect, cornerWidth: pillSize.height / 2, cornerHeight: pillSize.height / 2, transform: nil)
        context.addPath(path)
        context.setFillColor(NSColor.black.withAlphaComponent(0.68).cgColor)
        context.fillPath()
        context.restoreGState()
        (hint as NSString).draw(at: NSPoint(x: pillRect.minX + 12, y: pillRect.minY + 6), withAttributes: attrs)
    }

    // MARK: - Mouse & Cursor

    static func resolveCursor(
        phase: CapturePhase,
        activeTool: AnnotationTool?,
        selectionRect: CGRect,
        toolbarFrame: CGRect?,
        activeTextFrame: CGRect?,
        point: CGPoint
    ) -> OverlayCanvasCursor {
        if phase == .selecting {
            return .crosshair
        }
        if let toolbarFrame, toolbarFrame.contains(point) {
            return .arrow
        }
        if let activeTextFrame, activeTextFrame.contains(point) {
            return .iBeam
        }
        if handleHitTest(at: point, in: selectionRect) != nil {
            return .crosshair
        }
        guard selectionRect.contains(point) else {
            return .arrow
        }
        if let activeTool {
            switch activeTool {
            case .text: return .iBeam
            case .arrow, .shape, .brush, .redact: return .crosshair
            }
        }
        return .openHand
    }

    func refreshCursorForCurrentMouse() {
        guard let window, !window.ignoresMouseEvents else { return }
        let localPoint = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        guard bounds.contains(localPoint) else { return }
        updateCursor(at: localPoint)
    }

    override func mouseMoved(with event: NSEvent) {
        guard window?.ignoresMouseEvents != true else { return }
        if interactionLocked {
            NSCursor.arrow.set()
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        if session.phase == .selecting {
            updateHover(at: point)
        }
        updateCursor(at: point)
    }

    override func mouseEntered(with event: NSEvent) {
        guard window?.ignoresMouseEvents != true else { return }
        if interactionLocked {
            NSCursor.arrow.set()
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        updateCursor(at: point)
    }

    override func mouseExited(with event: NSEvent) {
        guard window?.ignoresMouseEvents != true else { return }
        if interactionLocked {
            NSCursor.arrow.set()
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        if bounds.contains(point) {
            updateCursor(at: point)
        } else {
            NSCursor.arrow.set()
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        guard window?.ignoresMouseEvents != true else { return }
        if interactionLocked {
            NSCursor.arrow.set()
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        updateCursor(at: point)
    }

    private func updateHover(at point: CGPoint) {
        actions.onHoverEnteredDisplay(snapshot.displayID)
        let windowRect = WindowInspector.window(at: point, in: snapshot.windows)?.frameInDisplay
        if session.hoveredWindowRect != windowRect {
            session.hoveredWindowRect = windowRect
            needsDisplay = true
        }
    }

    private func updateCursor(at point: CGPoint) {
        if let dragMode {
            switch dragMode {
            case .selectingRegion, .resizingSelection, .pendingDraw, .drawing:
                OverlayCanvasCursor.crosshair.nsCursor.set()
            case .movingSelection, .movingAnnotation:
                OverlayCanvasCursor.openHand.nsCursor.set()
            }
            return
        }

        let toolbarFrame = [mainToolbarHost, accessoryToolbarHost].compactMap { $0 }.first {
            !$0.isHidden && $0.frame.contains(point)
        }?.frame
        let cursor = Self.resolveCursor(
            phase: session.phase,
            activeTool: session.activeTool,
            selectionRect: session.selectionRect,
            toolbarFrame: toolbarFrame,
            activeTextFrame: activeTextView?.frame,
            point: point
        )
        cursor.nsCursor.set()
    }

    override func mouseDown(with event: NSEvent) {
        if interactionLocked {
            actions.onInactiveDisplayClick()
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        window?.makeFirstResponder(self)

        if let textView = activeTextView {
            if !textView.frame.contains(point) {
                commitActiveTextEditing()
            }
            return
        }

        switch session.phase {
        case .selecting:
            dragMode = .selectingRegion(start: point)
            if session.hoveredWindowRect != nil {
                needsDisplay = true
            }
        case .editing:
            if let handle = handleHitTest(at: point) {
                dragMode = .resizingSelection(handle: handle, initialRect: session.selectionRect)
                return
            }

            if let tool = session.activeTool {
                if tool == .text {
                    if let hit = session.topAnnotation(at: point), case .text = hit.kind {
                        beginEditingTextAnnotation(hit)
                        return
                    }
                    if session.selectionRect.contains(point) {
                        beginNewTextAnnotation(at: point)
                    }
                    return
                }

                let hitID = session.topAnnotation(at: point)?.id
                dragMode = .pendingDraw(tool: tool, start: point, hitAnnotationID: hitID)
                return
            }

            // Select / move mode
            if let hit = session.topAnnotation(at: point) {
                if event.clickCount == 2, case .text = hit.kind {
                    beginEditingTextAnnotation(hit)
                    return
                }
                session.noteAnnotationFocused(hit.id)
                dragMode = .movingAnnotation(id: hit.id, lastPoint: point, snapshotPushed: false)
                needsDisplay = true
                return
            }

            session.selectedAnnotationID = nil
            if session.selectionRect.contains(point) {
                dragMode = .movingSelection(start: point, initialRect: session.selectionRect)
            }
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if interactionLocked { return }
        let point = convert(event.locationInWindow, from: nil)
        let shift = event.modifierFlags.contains(.shift)
        guard let mode = dragMode else { return }

        switch mode {
        case .selectingRegion(let start):
            if hypot(point.x - start.x, point.y - start.y) >= 4 {
                session.selectionRect = DisplayGeometry.anchoredDragRect(from: start, to: point, in: bounds.size)
                session.hoveredWindowRect = nil
                needsDisplay = true
            }

        case let .movingSelection(start, initialRect):
            let dx = point.x - start.x
            let dy = point.y - start.y
            let maxX = max(0, bounds.width - initialRect.width)
            let maxY = max(0, bounds.height - initialRect.height)
            let nx = max(0, min(maxX, initialRect.minX + dx))
            let ny = max(0, min(maxY, initialRect.minY + dy))
            session.selectionRect = CGRect(x: nx, y: ny, width: initialRect.width, height: initialRect.height)
            noteSessionContentMutated()
            refreshToolbarLayout()
            needsDisplay = true

        case let .resizingSelection(handle, initialRect):
            session.selectionRect = resizedRect(initialRect, handle: handle, to: point)
            noteSessionContentMutated()
            refreshToolbarLayout()
            needsDisplay = true

        case let .movingAnnotation(id, lastPoint, snapshotPushed):
            let delta = CGPoint(x: point.x - lastPoint.x, y: point.y - lastPoint.y)
            guard delta != .zero else { return }
            var pushed = snapshotPushed
            if !pushed {
                session.pushUndoSnapshot()
                pushed = true
            }
            session.moveAnnotation(id: id, by: delta)
            noteSessionContentMutated()
            dragMode = .movingAnnotation(id: id, lastPoint: point, snapshotPushed: pushed)
            needsDisplay = true

        case let .pendingDraw(tool, start, _):
            if hypot(point.x - start.x, point.y - start.y) >= 4 {
                dragMode = .drawing(tool: tool, start: start, points: [start, point])
                noteSessionContentMutated()
                updateDraft(tool: tool, start: start, current: point, points: [start, point], square: shift)
            }

        case let .drawing(tool, start, existingPoints):
            var points = existingPoints
            if tool == .brush {
                if let last = points.last, hypot(point.x - last.x, point.y - last.y) >= 2 {
                    points.append(point)
                }
                dragMode = .drawing(tool: tool, start: start, points: points)
            }
            updateDraft(tool: tool, start: start, current: point, points: points, square: shift)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if interactionLocked { return }
        let point = convert(event.locationInWindow, from: nil)
        let shift = event.modifierFlags.contains(.shift)
        defer {
            dragMode = nil
            updateCursor(at: point)
        }
        guard let mode = dragMode else { return }

        switch mode {
        case .selectingRegion(let start):
            let width = abs(point.x - start.x)
            let height = abs(point.y - start.y)
            let rect: CGRect
            if hypot(width, height) < 4 {
                guard let window = WindowInspector.window(at: point, in: snapshot.windows) else {
                    session.selectionRect = .zero
                    session.hoveredWindowRect = nil
                    needsDisplay = true
                    return
                }
                rect = window.frameInDisplay
            } else {
                rect = DisplayGeometry.anchoredDragRect(from: start, to: point, in: bounds.size)
            }
            session.enterEditing(with: rect)
            actions.onSelectionLocked(snapshot.displayID)
            refreshToolbarLayout()
            needsDisplay = true

        case .movingSelection, .resizingSelection:
            refreshToolbarLayout()
            needsDisplay = true

        case .movingAnnotation:
            needsDisplay = true

        case let .pendingDraw(_, _, hitAnnotationID):
            if let hitAnnotationID {
                if event.clickCount == 2,
                   let hit = session.annotations.first(where: { $0.id == hitAnnotationID }),
                   case .text = hit.kind {
                    beginEditingTextAnnotation(hit)
                    return
                }
                session.noteAnnotationFocused(hitAnnotationID)
            } else {
                session.selectedAnnotationID = nil
            }
            refreshToolbarLayout()
            needsDisplay = true

        case let .drawing(tool, start, points):
            updateDraft(tool: tool, start: start, current: point, points: points, square: shift)
            if tool == .redact, session.redactTextOnly {
                session.draftAnnotation = nil
                let rect = session.textRedactMarquee?.standardized.intersection(session.selectionRect.standardized) ?? .zero
                if rect.width >= 4, rect.height >= 4, !session.isBusyWithOCR {
                    session.textRedactMarquee = rect
                    actions.onRedactText(snapshot.displayID, rect)
                } else {
                    session.textRedactMarquee = nil
                }
            } else if let finished = session.draftAnnotation {
                session.draftAnnotation = nil
                session.textRedactMarquee = nil
                if isMeaningfulAnnotation(finished) {
                    session.commitAnnotation(finished)
                    noteSessionContentMutated()
                }
            }
            refreshToolbarLayout()
            needsDisplay = true
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if interactionLocked {
            actions.onInactiveDisplayClick()
            return
        }
        guard session.phase == .editing else {
            actions.onCancel()
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        guard let hit = session.topAnnotation(at: point) else { return }
        session.noteAnnotationFocused(hit.id)
        needsDisplay = true

        let menu = NSMenu()
        if case .text = hit.kind {
            let editItem = NSMenuItem(title: String(localized: "编辑文字"), action: #selector(contextEditText(_:)), keyEquivalent: "")
            editItem.representedObject = hit.id
            editItem.target = self
            menu.addItem(editItem)
        }
        let deleteItem = NSMenuItem(title: String(localized: "删除标注"), action: #selector(contextDeleteAnnotation(_:)), keyEquivalent: "")
        deleteItem.representedObject = hit.id
        deleteItem.target = self
        menu.addItem(deleteItem)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func contextEditText(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let annotation = session.annotations.first(where: { $0.id == id }) else { return }
        beginEditingTextAnnotation(annotation)
    }

    @objc private func contextDeleteAnnotation(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        session.deleteAnnotation(id: id)
        noteSessionContentMutated()
        refreshToolbarLayout()
        needsDisplay = true
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        if interactionLocked {
            if Int(event.keyCode) == kVK_Escape {
                actions.onCancel()
            }
            return
        }
        // When text editing is active, keyboard events go exclusively to the text editor.
        if session.isEditingText || activeTextView != nil {
            return
        }

        let keyCode = Int(event.keyCode)
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if keyCode == kVK_Escape {
            actions.onCancel()
            return
        }

        if session.phase == .editing {
            if keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter {
                actions.onCopyImage(snapshot.displayID)
                return
            }
            if keyCode == kVK_ANSI_Z && mods == .command {
                if session.undo() {
                    noteSessionContentMutated()
                    refreshToolbarLayout()
                    needsDisplay = true
                }
                return
            }
            if keyCode == kVK_Delete || keyCode == kVK_ForwardDelete {
                if session.hasSelectedAnnotation {
                    session.deleteSelectedAnnotation()
                    noteSessionContentMutated()
                    refreshToolbarLayout()
                    needsDisplay = true
                }
                return
            }
        }
        super.keyDown(with: event)
    }

    // MARK: - Inline Text Editing

    private func beginNewTextAnnotation(at point: CGPoint) {
        noteSessionContentMutated()
        commitActiveTextEditing()
        let annotation = Annotation(kind: .text(
            origin: point,
            text: "",
            color: session.selectedColor,
            fontSize: session.selectedFontSize
        ))
        activeTextID = annotation.id
        activeTextIsNew = true
        activeTextOriginalText = ""
        session.editingTextAnnotationID = annotation.id
        session.noteAnnotationFocused(annotation.id)
        presentTextEditor(for: annotation)
    }

    private func beginEditingTextAnnotation(_ annotation: Annotation) {
        guard case let .text(_, text, color, fontSize) = annotation.kind else { return }
        noteSessionContentMutated()
        commitActiveTextEditing()
        session.selectedColor = color
        session.selectedFontSize = fontSize
        activeTextID = annotation.id
        activeTextIsNew = false
        activeTextOriginalText = text
        session.editingTextAnnotationID = annotation.id
        session.noteAnnotationFocused(annotation.id)
        presentTextEditor(for: annotation)
        needsDisplay = true
    }

    private func presentTextEditor(for annotation: Annotation) {
        guard case let .text(origin, text, color, fontSize) = annotation.kind else { return }
        let tv = InlineAnnotationTextView(frame: NSRect(origin: origin, size: CGSize(width: 140, height: 32)))
        tv.string = text
        tv.applyStyle(color: color, fontSize: fontSize)
        tv.onTextChange = { [weak self, weak tv] _ in
            guard let self, let tv else { return }
            self.resizeTextView(tv)
        }
        tv.onCommit = { [weak self] in
            self?.commitActiveTextEditing()
        }
        addSubview(tv)
        activeTextView = tv
        resizeTextView(tv)
        window?.makeFirstResponder(tv)
    }

    private func resizeTextView(_ tv: InlineAnnotationTextView) {
        let size = Annotation.measuredTextSize(tv.string, fontSize: tv.font?.pointSize ?? session.selectedFontSize)
        let maxW = max(80, bounds.width - tv.frame.minX - 16)
        let maxH = max(36, bounds.height - tv.frame.minY - 16)
        tv.frame.size = NSSize(width: min(maxW, max(90, size.width + 12)), height: min(maxH, max(30, size.height)))
    }

    func commitActiveTextEditing() {
        guard let tv = activeTextView, let editingID = activeTextID else { return }
        let rawText = tv.string.trimmingCharacters(in: .newlines)
        let origin = tv.frame.origin
        tv.removeFromSuperview()
        activeTextView = nil
        activeTextID = nil
        session.editingTextAnnotationID = nil

        if activeTextIsNew {
            if !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let annotation = Annotation(id: editingID, kind: .text(
                    origin: origin,
                    text: rawText,
                    color: session.selectedColor,
                    fontSize: session.selectedFontSize
                ))
                session.commitAnnotation(annotation)
            } else {
                session.selectedAnnotationID = nil
            }
        } else {
            if rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                session.deleteAnnotation(id: editingID)
            } else if rawText != activeTextOriginalText {
                let updated = Annotation(id: editingID, kind: .text(
                    origin: origin,
                    text: rawText,
                    color: session.selectedColor,
                    fontSize: session.selectedFontSize
                ))
                session.updateAnnotation(updated, recordUndo: true)
            } else if let idx = session.annotations.firstIndex(where: { $0.id == editingID }) {
                let updated = Annotation(id: editingID, kind: .text(
                    origin: origin,
                    text: rawText,
                    color: session.selectedColor,
                    fontSize: session.selectedFontSize
                ))
                if session.annotations[idx] != updated {
                    session.updateAnnotation(updated, recordUndo: true)
                }
            }
        }

        window?.makeFirstResponder(self)
        noteSessionContentMutated()
        refreshToolbarLayout()
        needsDisplay = true
    }

    private func noteSessionContentMutated() {
        actions.onSessionContentMutated(snapshot.displayID)
    }

    // MARK: - Helpers

    private func updateDraft(tool: AnnotationTool, start: CGPoint, current: CGPoint, points: [CGPoint], square: Bool) {
        switch tool {
        case .arrow:
            session.draftAnnotation = Annotation(kind: .arrow(
                start: start,
                end: current,
                color: session.selectedColor,
                lineWidth: session.selectedLineWidth
            ))
        case .shape:
            let rect = Annotation.constrainedRect(from: start, to: current, square: square)
            session.draftAnnotation = Annotation(kind: .shape(
                kind: session.selectedShapeKind,
                rect: rect,
                color: session.selectedColor,
                lineWidth: session.selectedLineWidth
            ))
        case .brush:
            session.draftAnnotation = Annotation(kind: .brush(
                points: points,
                color: session.selectedColor,
                lineWidth: session.selectedLineWidth
            ))
        case .redact:
            let rect = Annotation.constrainedRect(from: start, to: current, square: false)
            if session.redactTextOnly {
                session.draftAnnotation = nil
                session.textRedactMarquee = rect
            } else {
                session.textRedactMarquee = nil
                session.draftAnnotation = Annotation(kind: .redact(
                    style: session.selectedRedactStyle,
                    level: session.selectedRedactLevel,
                    rect: rect
                ))
            }
        case .text:
            break
        }
        needsDisplay = true
    }

    private func isMeaningfulAnnotation(_ annotation: Annotation) -> Bool {
        switch annotation.kind {
        case let .arrow(start, end, _, _):
            return hypot(end.x - start.x, end.y - start.y) >= 4
        case let .shape(_, rect, _, _):
            return rect.width >= 3 && rect.height >= 3
        case let .brush(points, _, _):
            return points.count >= 2
        case let .redact(_, _, rect):
            return rect.width >= 4 && rect.height >= 4
        case let .text(_, text, _, _):
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private static func point(for handle: HandlePosition, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: CGPoint(x: rect.minX, y: rect.minY)
        case .top: CGPoint(x: rect.midX, y: rect.minY)
        case .topRight: CGPoint(x: rect.maxX, y: rect.minY)
        case .right: CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: CGPoint(x: rect.maxX, y: rect.maxY)
        case .bottom: CGPoint(x: rect.midX, y: rect.maxY)
        case .bottomLeft: CGPoint(x: rect.minX, y: rect.maxY)
        case .left: CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    private static func handleHitTest(at p: CGPoint, in rect: CGRect) -> HandlePosition? {
        for handle in HandlePosition.allCases {
            let hp = point(for: handle, in: rect)
            if hypot(p.x - hp.x, p.y - hp.y) <= 9 {
                return handle
            }
        }
        return nil
    }

    private func handleHitTest(at p: CGPoint) -> HandlePosition? {
        Self.handleHitTest(at: p, in: session.selectionRect)
    }

    private func resizedRect(_ rect: CGRect, handle: HandlePosition, to p: CGPoint) -> CGRect {
        let clampedX = max(0, min(bounds.width, p.x))
        let clampedY = max(0, min(bounds.height, p.y))
        var minX = rect.minX
        var maxX = rect.maxX
        var minY = rect.minY
        var maxY = rect.maxY

        switch handle {
        case .topLeft: minX = clampedX; minY = clampedY
        case .top: minY = clampedY
        case .topRight: maxX = clampedX; minY = clampedY
        case .right: maxX = clampedX
        case .bottomRight: maxX = clampedX; maxY = clampedY
        case .bottom: maxY = clampedY
        case .bottomLeft: minX = clampedX; maxY = clampedY
        case .left: minX = clampedX
        }

        let newRect = CGRect(
            x: min(minX, maxX),
            y: min(minY, maxY),
            width: max(8, abs(maxX - minX)),
            height: max(8, abs(maxY - minY))
        )
        return DisplayGeometry.clampedSelectionRect(newRect, in: bounds.size, minSize: 8)
    }
}
