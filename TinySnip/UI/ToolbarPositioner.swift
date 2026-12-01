import CoreGraphics

struct ToolbarPlacement: Equatable, Sendable {
    let origin: CGPoint
    /// True when the toolbar sits above the selection (so contextual options should appear above the main bar).
    let placedAbove: Bool
}

enum ToolbarPositioner {
    /// Computes an on-screen origin for the combined floating toolbar container,
    /// avoiding overlap with `selectionRect` whenever space allows, and clamping safely inside `screenBounds`.
    static func computeLayout(
        selectionRect: CGRect,
        screenBounds: CGRect,
        containerSize: CGSize,
        margin: CGFloat = 10,
        gap: CGFloat = 8
    ) -> ToolbarPlacement {
        let safe = screenBounds.insetBy(dx: margin, dy: margin)
        let w = containerSize.width
        let h = containerSize.height

        let minX = safe.minX
        let maxX = max(minX, safe.maxX - w)
        let clampedX = max(minX, min(maxX, selectionRect.maxX - w))

        let belowY = selectionRect.maxY + gap
        if belowY + h <= safe.maxY {
            return ToolbarPlacement(origin: CGPoint(x: clampedX, y: belowY), placedAbove: false)
        }

        let aboveY = selectionRect.minY - gap - h
        if aboveY >= safe.minY {
            return ToolbarPlacement(origin: CGPoint(x: clampedX, y: aboveY), placedAbove: true)
        }

        // Fallback for full-screen or near-full-height selections: place inside near bottom-right.
        let minY = safe.minY
        let maxY = max(minY, safe.maxY - h)
        let insideY = max(minY, min(maxY, selectionRect.maxY - h - margin))
        return ToolbarPlacement(origin: CGPoint(x: clampedX, y: insideY), placedAbove: true)
    }

    static func dimensionBadgeOrigin(
        selectionRect: CGRect,
        screenBounds: CGRect,
        badgeSize: CGSize,
        margin: CGFloat = 8,
        gap: CGFloat = 6
    ) -> CGPoint {
        let safe = screenBounds.insetBy(dx: margin, dy: margin)
        let maxX = max(safe.minX, safe.maxX - badgeSize.width)
        let x = max(safe.minX, min(maxX, selectionRect.minX))

        let aboveY = selectionRect.minY - badgeSize.height - gap
        if aboveY >= safe.minY {
            return CGPoint(x: x, y: aboveY)
        }
        let insideY = min(safe.maxY - badgeSize.height, selectionRect.minY + gap)
        return CGPoint(x: x, y: max(safe.minY, insideY))
    }
}
