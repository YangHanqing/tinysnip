import CoreGraphics

struct ToolbarPlacement: Equatable, Sendable {
    let origin: CGPoint
    /// True when the primary bar sits above the selection or uses the inside fallback.
    let placedAbove: Bool
}

struct ToolbarAccessoryPlacement: Equatable, Sendable {
    let frame: CGRect
    let placedAbove: Bool
}

enum ToolbarPositioner {
    /// Positions the primary bar. Never pass accessory dimensions here: opening a tool
    /// or displaying a status message must not move the primary controls.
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

    /// Grow away from the selection when possible. If the preferred edge is cramped,
    /// put the accessories on the other side of the stationary primary bar.
    static func accessoryPlacement(
        mainFrame: CGRect,
        accessorySize: CGSize,
        preferAbove: Bool,
        screenBounds: CGRect,
        margin: CGFloat = 10,
        gap: CGFloat = 8
    ) -> ToolbarAccessoryPlacement? {
        let safe = screenBounds.insetBy(dx: margin, dy: margin)
        guard safe.width > 0, safe.height > 0, accessorySize.width > 0, accessorySize.height > 0 else { return nil }

        let above = max(0, mainFrame.minY - gap - safe.minY)
        let below = max(0, safe.maxY - mainFrame.maxY - gap)
        let preferredSpace = preferAbove ? above : below
        let otherSpace = preferAbove ? below : above
        let placeAbove = preferredSpace >= accessorySize.height || preferredSpace >= otherSpace ? preferAbove : !preferAbove
        let height = min(accessorySize.height, placeAbove ? above : below)
        guard height > 0 else { return nil }

        let width = min(accessorySize.width, safe.width)
        let x = max(safe.minX, min(safe.maxX - width, mainFrame.maxX - width))
        let y = placeAbove ? mainFrame.minY - gap - height : mainFrame.maxY + gap
        return ToolbarAccessoryPlacement(
            frame: CGRect(x: x, y: y, width: width, height: height),
            placedAbove: placeAbove
        )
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
