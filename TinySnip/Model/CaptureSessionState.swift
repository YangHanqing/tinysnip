import Foundation
import Observation

enum CapturePhase: Equatable, Sendable {
    case selecting
    case editing
}

enum StatusRetryAction: Equatable, Sendable {
    case ocr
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
    var selectedRedactStyle: RedactStyle = .blur

    var annotations: [Annotation] = []
    var selectedAnnotationID: UUID?
    var editingTextAnnotationID: UUID?
    var draftAnnotation: Annotation?
    private(set) var undoStack: [[Annotation]] = []

    var isRunningOCR: Bool = false
    var statusMessage: StatusBanner?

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
        selectedAnnotationID = annotation.id
        statusMessage = nil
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
