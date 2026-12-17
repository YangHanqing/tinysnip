import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

enum AnnotationRenderer {
    /// Draws a `CGImage` right-side-up inside a flipped (top-left origin) CoreGraphics context.
    static func drawCGImage(_ image: CGImage, in rect: CGRect, flippedContext context: CGContext) {
        context.saveGState()
        context.translateBy(x: 0, y: rect.minY + rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: rect)
        context.restoreGState()
    }

    /// Uses the export's source-pixel crop for the preview clip. An inherited
    /// fractional clip must not blend original pixels through a privacy edge.
    static func clipToExportSelection(
        selectionRect: CGRect,
        in context: CGContext,
        displaySize: CGSize,
        imagePixelSize: CGSize
    ) {
        let grid = PrivacyRedactionGrid(displaySize: displaySize, imagePixelSize: imagePixelSize)
        let pixels = DisplayGeometry.localRectToPixelRect(
            selectionRect, displaySize: displaySize, imagePixelSize: imagePixelSize
        )
        if pixels.isEmpty {
            context.clip(to: .zero)
            return
        }
        let aligned = PrivacyRedactionGrid.wholeDevicePixels(grid.displayRect(forPixels: pixels), in: context)
        context.clip(to: aligned)
    }

    /// Draws all annotations in flipped display-point coordinates.
    static func drawAnnotations(
        _ annotations: [Annotation],
        in context: CGContext,
        displaySize: CGSize,
        effectCache: EffectImageCache?,
        imagePixelSize: CGSize? = nil
    ) {
        let nativeSize = imagePixelSize ?? effectCache?.pixelSize
            ?? context.convertToDeviceSpace(CGRect(origin: .zero, size: displaySize)).standardized.size
        let grid = PrivacyRedactionGrid(displaySize: displaySize, imagePixelSize: nativeSize)
        let blurCache = effectCache?.pixelSize == nativeSize ? effectCache : nil
        let privacy = annotations.compactMap { annotation -> (RedactStyle, RedactLevel, CGRect)? in
            guard case let .redact(style, level, rect) = annotation.kind,
                  style == .mosaic || style == .solidCover,
                  let pixels = grid.pixelsCovering(rect) else { return nil }
            return (style, level, pixels)
        }
        let coverage = privacy.map { $0.2 }
        blurCache?.updatePrivacyCoverage(coverage)

        func destination(_ pixels: CGRect) -> CGRect {
            PrivacyRedactionGrid.wholeDevicePixels(grid.displayRect(forPixels: pixels), in: context)
        }

        // Only Frosted Glass may sample screenshot colors, and it sees the
        // already-sanitized source anywhere a privacy layer will be drawn.
        for annotation in annotations {
            guard case let .redact(style, level, rect) = annotation.kind, style == .blur else { continue }
            let normalized = rect.standardized
            guard normalized.width >= 1, normalized.height >= 1 else { continue }
            if let image = blurCache?.blurredImage(level: level, protecting: coverage) {
                context.saveGState()
                context.clip(to: normalized)
                drawCGImage(image, in: grid.displayBounds, flippedContext: context)
                context.restoreGState()
            } else if let pixels = grid.pixelsCovering(normalized) {
                // A filter/allocation failure must not make any affected region transparent.
                PrivacyMosaic.drawSolid(in: destination(pixels), context: context)
            }
        }

        // Any ordering of redactions must keep already-obscured pixels
        // private. Solid covers intentionally override even the opaque pattern.
        for (style, level, pixels) in privacy where style == .mosaic {
            PrivacyMosaic.draw(in: destination(pixels), level: level, context: context)
        }
        for (style, _, pixels) in privacy where style == .solidCover {
            PrivacyMosaic.drawSolid(in: destination(pixels), context: context)
        }

        for annotation in annotations {
            switch annotation.kind {
            case .redact:
                break
            case let .arrow(start, end, color, lineWidth):
                drawArrow(start: start, end: end, color: color, lineWidth: lineWidth, in: context)
            case let .shape(kind, rect, color, lineWidth):
                drawShape(kind: kind, rect: rect, color: color, lineWidth: lineWidth, in: context)
            case let .brush(points, color, lineWidth):
                drawBrush(points: points, color: color, lineWidth: lineWidth, in: context)
            case let .text(origin, text, color, fontSize):
                drawText(origin: origin, text: text, color: color, fontSize: fontSize, in: context)
            }
        }
    }

    /// Renders the cropped selection with all redactions and annotations at native display pixel resolution.
    static func renderCompositeImage(
        baseImage: CGImage,
        displaySize: CGSize,
        selectionRect: CGRect,
        annotations: [Annotation],
        effectCache: EffectImageCache?
    ) -> CGImage? {
        let imagePixelSize = CGSize(width: baseImage.width, height: baseImage.height)
        let pixelRect = DisplayGeometry.localRectToPixelRect(
            selectionRect,
            displaySize: displaySize,
            imagePixelSize: imagePixelSize
        )
        let outW = Int(pixelRect.width)
        let outH = Int(pixelRect.height)
        guard outW > 0, outH > 0, let cropped = baseImage.cropping(to: pixelRect) else {
            return nil
        }

        let colorSpace = baseImage.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        context.interpolationQuality = .high
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: outW, height: outH))

        let scaleX = imagePixelSize.width / displaySize.width
        let scaleY = imagePixelSize.height / displaySize.height
        let originXInDisplay = pixelRect.minX / scaleX
        let originYInDisplay = pixelRect.minY / scaleY

        // Transform into flipped display-point coordinates aligned with the cropped top-left pixel.
        context.saveGState()
        context.translateBy(x: 0, y: CGFloat(outH))
        context.scaleBy(x: scaleX, y: -scaleY)
        context.translateBy(x: -originXInDisplay, y: -originYInDisplay)
        drawAnnotations(
            annotations, in: context, displaySize: displaySize,
            effectCache: effectCache, imagePixelSize: imagePixelSize
        )
        context.restoreGState()

        return context.makeImage()
    }

    static func pngData(from cgImage: CGImage, backingScale: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        let dpi = max(72.0, 72.0 * backingScale)
        let properties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi
        ]
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    // MARK: - Individual Primitives

    private static func drawArrow(
        start: CGPoint,
        end: CGPoint,
        color: AnnotationColor,
        lineWidth: CGFloat,
        in context: CGContext
    ) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 1 else { return }

        let ux = dx / length
        let uy = dy / length
        let headLength = min(length * 0.65, max(14, lineWidth * 4.2))
        let headHalfWidth = headLength * 0.48
        let shaftEnd = CGPoint(x: end.x - ux * (headLength * 0.72), y: end.y - uy * (headLength * 0.72))

        context.saveGState()
        context.setStrokeColor(color.cgColor)
        context.setFillColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        if length > headLength * 0.72 {
            context.beginPath()
            context.move(to: start)
            context.addLine(to: shaftEnd)
            context.strokePath()
        }

        let px = -uy
        let py = ux
        let baseCenter = CGPoint(x: end.x - ux * headLength, y: end.y - uy * headLength)
        let leftWing = CGPoint(x: baseCenter.x + px * headHalfWidth, y: baseCenter.y + py * headHalfWidth)
        let rightWing = CGPoint(x: baseCenter.x - px * headHalfWidth, y: baseCenter.y - py * headHalfWidth)

        context.beginPath()
        context.move(to: end)
        context.addLine(to: leftWing)
        context.addLine(to: shaftEnd)
        context.addLine(to: rightWing)
        context.closePath()
        context.fillPath()
        context.restoreGState()
    }

    private static func drawShape(
        kind: ShapeKind,
        rect: CGRect,
        color: AnnotationColor,
        lineWidth: CGFloat,
        in context: CGContext
    ) {
        let normalized = rect.standardized
        guard normalized.width >= 1 || normalized.height >= 1 else { return }
        context.saveGState()
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineJoin(.round)
        switch kind {
        case .rectangle:
            context.stroke(normalized)
        case .ellipse:
            context.strokeEllipse(in: normalized)
        }
        context.restoreGState()
    }

    private static func drawBrush(
        points: [CGPoint],
        color: AnnotationColor,
        lineWidth: CGFloat,
        in context: CGContext
    ) {
        guard let first = points.first else { return }
        context.saveGState()
        context.setStrokeColor(color.cgColor)
        context.setFillColor(color.cgColor)
        context.setLineWidth(lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        if points.count == 1 {
            let r = lineWidth / 2
            context.fillEllipse(in: CGRect(x: first.x - r, y: first.y - r, width: lineWidth, height: lineWidth))
            context.restoreGState()
            return
        }

        context.beginPath()
        context.move(to: first)
        if points.count == 2 {
            context.addLine(to: points[1])
        } else {
            for i in 1..<(points.count - 1) {
                let mid = CGPoint(
                    x: (points[i].x + points[i + 1].x) * 0.5,
                    y: (points[i].y + points[i + 1].y) * 0.5
                )
                context.addQuadCurve(to: mid, control: points[i])
            }
            if let last = points.last {
                context.addLine(to: last)
            }
        }
        context.strokePath()
        context.restoreGState()
    }

    private static func drawText(
        origin: CGPoint,
        text: String,
        color: AnnotationColor,
        fontSize: CGFloat,
        in context: CGContext
    ) {
        guard !text.isEmpty else { return }
        let previousContext = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        defer { NSGraphicsContext.current = previousContext }

        let shadow = NSShadow()
        shadow.shadowColor = (color == .black ? NSColor.white : NSColor.black).withAlphaComponent(0.38)
        shadow.shadowBlurRadius = 2.5
        shadow.shadowOffset = NSSize(width: 0, height: -1)

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
            .foregroundColor: color.nsColor,
            .shadow: shadow
        ]
        let size = Annotation.measuredTextSize(text, fontSize: fontSize)
        let drawRect = CGRect(x: origin.x + 8, y: origin.y + 4, width: size.width - 14, height: size.height - 6)
        (text as NSString).draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes)
    }
}
