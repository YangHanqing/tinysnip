import Foundation
import Observation

enum CapturePhase: Equatable, Sendable {
    case selecting
    case editing
}

enum StatusRetryAction: Equatable, Sendable {
    case ocr
    case redactText
    case copyImage
    case savePNG
}

struct StatusBanner: Equatable, Sendable {
    let message: String
    let isError: Bool
    var isProgress: Bool
    var canCancelOCR: Bool
    let retryAction: StatusRetryAction?

    init(
        message: String,
        isError: Bool,
        isProgress: Bool = false,
        canCancelOCR: Bool = false,
        retryAction: StatusRetryAction? = nil
    ) {
        self.message = message
        self.isError = isError
        self.isProgress = isProgress
        self.canCancelOCR = canCancelOCR
        self.retryAction = retryAction
    }
}

@MainActor
@Observable
final class CaptureSessionState {
    static let lineWidthPresets: [CGFloat] = [2.0, 3.5, 6.0]
    static let fontSizePresets: [CGFloat] = [15.0, 18.0, 24.0]

    var phase: CapturePhase = .selecting
    var selectionRect: CGRect = .zero
    var hoveredWindowRect: CGRect?

    /// `nil` means select / move mode.
    var activeTool: AnnotationTool?
    var selectedColor: AnnotationColor = .red
    var selectedLineWidth: CGFloat = 3.5
    var selectedFontSize: CGFloat = 18.0
    var selectedShapeKind: ShapeKind = .rectangle
    var selectedRedactStyle: RedactStyle {
        didSet {
            guard oldValue != selectedRedactStyle else { return }
            onRedactPreferenceChanged?(selectedRedactStyle, selectedRedactLevel)
        }
    }
    var selectedRedactLevel: RedactLevel {
        didSet {
            guard oldValue != selectedRedactLevel else { return }
            onRedactPreferenceChanged?(selectedRedactStyle, selectedRedactLevel)
        }
    }
    /// When set, a redact drag mosaics only recognized text inside the box.
    var redactTextOnly: Bool {
        didSet {
            guard oldValue != redactTextOnly else { return }
            onRedactTextOnlyChanged?(redactTextOnly)
        }
    }

    @ObservationIgnored private let onRedactPreferenceChanged: ((RedactStyle, RedactLevel) -> Void)?
    @ObservationIgnored private let onRedactTextOnlyChanged: ((Bool) -> Void)?

    /// Redactions that follow the level picker: the latest stroke or text-only batch,
    /// replaced when another redact annotation is focused.
    private(set) var liveRedactTargetIDs: [UUID] = []
    /// Dashed box shown while dragging or recognizing a text-only redaction.
    var textRedactMarquee: CGRect?
    /// Last text-only region, reused by the status banner retry action.
    var textRedactRequestRect: CGRect?

    var annotations: [Annotation] = []
    var selectedAnnotationID: UUID?
    var editingTextAnnotationID: UUID?
    var draftAnnotation: Annotation?
    private(set) var undoStack: [[Annotation]] = []

    var isRunningOCR: Bool = false
    var isRedactingText: Bool = false
    var statusMessage: StatusBanner?

    var isBusyWithOCR: Bool { isRunningOCR || isRedactingText }

    init(
        redactStyle: RedactStyle = .blur,
        redactLevel: RedactLevel = .medium,
        redactTextOnly: Bool = false,
        onRedactPreferenceChanged: ((RedactStyle, RedactLevel) -> Void)? = nil,
        onRedactTextOnlyChanged: ((Bool) -> Void)? = nil
    ) {
        self.selectedRedactStyle = redactStyle
        self.selectedRedactLevel = redactLevel
        self.redactTextOnly = redactTextOnly
        self.onRedactPreferenceChanged = onRedactPreferenceChanged
        self.onRedactTextOnlyChanged = onRedactTextOnlyChanged
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var isEditingText: Bool { editingTextAnnotationID != nil }
    var hasSelectedAnnotation: Bool {
        guard let id = selectedAnnotationID else { return false }
        return annotations.contains { $0.id == id }
    }

    func enterEditing(with rect: CGRect) {
        selectionRect = rect.standardized
        hoveredWindowRect = nil
        phase = .editing
        statusMessage = nil
    }

    func selectTool(_ tool: AnnotationTool) {
        if activeTool == tool {
            activeTool = nil
        } else {
            activeTool = tool
            selectedAnnotationID = nil
        }
    }

    func pushUndoSnapshot() {
        if undoStack.last != annotations {
            undoStack.append(annotations)
        }
    }

    func commitAnnotation(_ annotation: Annotation) {
        pushUndoSnapshot()
        annotations.append(annotation)
        statusMessage = nil
        noteAnnotationFocused(annotation.id)
    }

    func commitAnnotations(_ newAnnotations: [Annotation]) {
        guard !newAnnotations.isEmpty else { return }
        pushUndoSnapshot()
        annotations.append(contentsOf: newAnnotations)
        statusMessage = nil
        selectedAnnotationID = newAnnotations.last?.id
        let redactIDs = newAnnotations.compactMap { annotation -> UUID? in
            if case .redact = annotation.kind { return annotation.id }
            return nil
        }
        if !redactIDs.isEmpty {
            liveRedactTargetIDs = redactIDs
        }
    }

    /// Selects an annotation. Focusing a redaction makes its level follow the picker.
    func noteAnnotationFocused(_ id: UUID?) {
        selectedAnnotationID = id
        guard let id,
              let annotation = annotations.first(where: { $0.id == id }),
              case let .redact(_, level, _) = annotation.kind else { return }
        liveRedactTargetIDs = [id]
        if selectedRedactLevel != level {
            selectedRedactLevel = level
        }
    }

    /// Writes `selectedRedactLevel` onto the current redact operation.
    /// Returns true when an existing redaction or the in-progress draft changed.
    @discardableResult
    func applySelectedRedactLevelToLiveTargets() -> Bool {
        let ids = Set(liveRedactTargetIDs)
        var updated = annotations
        var changedAnnotations = false
        if !ids.isEmpty {
            for index in updated.indices {
                guard ids.contains(updated[index].id),
                      case let .redact(style, level, rect) = updated[index].kind,
                      level != selectedRedactLevel else { continue }
                changedAnnotations = true
                updated[index].kind = .redact(style: style, level: selectedRedactLevel, rect: rect)
            }
        }
        if changedAnnotations {
            pushUndoSnapshot()
            annotations = updated
        }

        var changedDraft = false
        if var draft = draftAnnotation,
           case let .redact(style, level, rect) = draft.kind,
           level != selectedRedactLevel {
            draft.kind = .redact(style: style, level: selectedRedactLevel, rect: rect)
            draftAnnotation = draft
            changedDraft = true
        }
        return changedAnnotations || changedDraft
    }

    func updateAnnotation(_ annotation: Annotation, recordUndo: Bool = false) {
        guard let idx = annotations.firstIndex(where: { $0.id == annotation.id }) else { return }
        if recordUndo && annotations[idx] != annotation {
            pushUndoSnapshot()
        }
        annotations[idx] = annotation
    }

    func moveAnnotation(id: UUID, by delta: CGPoint) {
        guard let idx = annotations.firstIndex(where: { $0.id == id }) else { return }
        annotations[idx] = annotations[idx].translated(by: delta)
    }

    func deleteAnnotation(id: UUID) {
        guard annotations.contains(where: { $0.id == id }) else { return }
        pushUndoSnapshot()
        annotations.removeAll { $0.id == id }
        if selectedAnnotationID == id {
            selectedAnnotationID = nil
        }
        if editingTextAnnotationID == id {
            editingTextAnnotationID = nil
        }
    }

    func deleteSelectedAnnotation() {
        guard let id = selectedAnnotationID else { return }
        deleteAnnotation(id: id)
    }

    /// Reverts the most recent annotation change while keeping `selectionRect` intact.
    @discardableResult
    func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        annotations = previous
        if let id = selectedAnnotationID, !annotations.contains(where: { $0.id == id }) {
            selectedAnnotationID = nil
        }
        if let id = editingTextAnnotationID, !annotations.contains(where: { $0.id == id }) {
            editingTextAnnotationID = nil
        }
        statusMessage = nil
        return true
    }

    func topAnnotation(at point: CGPoint) -> Annotation? {
        annotations.last { $0.hitTest(point: point) }
    }
}
