import CoreGraphics

/// Pure coordinate conversion utilities between CG global space, AppKit global space,
/// flipped display-local space (top-left origin), and native image pixel coordinates.
enum DisplayGeometry {
    /// Converts a rectangle from CG global coordinates (top-left of primary display, Y down)
    /// into AppKit global coordinates (bottom-left of primary display, Y up).
    static func cgGlobalToAppKit(_ cgRect: CGRect, primaryDisplayHeight: CGFloat) -> CGRect {
        CGRect(
            x: cgRect.minX,
            y: primaryDisplayHeight - cgRect.maxY,
            width: cgRect.width,
            height: cgRect.height
        )
    }

    /// Converts an AppKit global rectangle into a display's flipped local coordinates
    /// (origin at top-left of `screenFrame`, Y down).
    static func appKitToFlippedLocal(_ appKitRect: CGRect, screenFrame: CGRect) -> CGRect {
        CGRect(
            x: appKitRect.minX - screenFrame.minX,
            y: screenFrame.maxY - appKitRect.maxY,
            width: appKitRect.width,
            height: appKitRect.height
        )
    }

    /// Converts a selection rectangle in flipped display-local points into an exact, clamped
    /// pixel-space crop rectangle for the captured display `CGImage`.
    static func localRectToPixelRect(
        _ localRect: CGRect,
        displaySize: CGSize,
        imagePixelSize: CGSize
    ) -> CGRect {
        guard displaySize.width > 0, displaySize.height > 0,
              imagePixelSize.width > 0, imagePixelSize.height > 0 else {
            return .zero
        }
        let normalized = localRect.standardized
        let scaleX = imagePixelSize.width / displaySize.width
        let scaleY = imagePixelSize.height / displaySize.height

        let rawMinX = (normalized.minX * scaleX).rounded()
        let rawMinY = (normalized.minY * scaleY).rounded()
        let rawMaxX = (normalized.maxX * scaleX).rounded()
        let rawMaxY = (normalized.maxY * scaleY).rounded()

        let minX = max(0, min(imagePixelSize.width - 1, rawMinX))
        let minY = max(0, min(imagePixelSize.height - 1, rawMinY))
        let maxX = max(minX + 1, min(imagePixelSize.width, rawMaxX))
        let maxY = max(minY + 1, min(imagePixelSize.height, rawMaxY))

        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Clip the pointer endpoint first; clamping the size of an unbounded
    /// rectangle would slide its fixed drag anchor away from the mouse-down.
    static func anchoredDragRect(from start: CGPoint, to end: CGPoint, in size: CGSize) -> CGRect {
        func clip(_ point: CGPoint) -> CGPoint {
            CGPoint(
                x: max(0, min(size.width, point.x)),
                y: max(0, min(size.height, point.y))
            )
        }
        let anchor = clip(start)
        let endpoint = clip(end)
        let rect = CGRect(
            x: min(anchor.x, endpoint.x),
            y: min(anchor.y, endpoint.y),
            width: abs(anchor.x - endpoint.x),
            height: abs(anchor.y - endpoint.y)
        )
        return clampedSelectionRect(rect, in: size, minSize: 8)
    }

    /// Clamps a selection rectangle within `[0, displaySize]` while preserving at least `minSize`.
    static func clampedSelectionRect(_ rect: CGRect, in displaySize: CGSize, minSize: CGFloat = 4) -> CGRect {
        let std = rect.standardized
        let w = min(displaySize.width, max(minSize, std.width))
        let h = min(displaySize.height, max(minSize, std.height))
        let x = max(0, min(displaySize.width - w, std.minX))
        let y = max(0, min(displaySize.height - h, std.minY))
        return CGRect(x: x, y: y, width: w, height: h)
    }
}
