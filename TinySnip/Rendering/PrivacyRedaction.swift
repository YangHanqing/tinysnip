import CoreGraphics
import Foundation

/// Geometry for replacing every native pixel a privacy rectangle touches.
struct PrivacyRedactionGrid {
    let displaySize: CGSize
    let imagePixelSize: CGSize

    var displayBounds: CGRect { CGRect(origin: .zero, size: displaySize) }

    func pixelsCovering(_ rect: CGRect) -> CGRect? {
        guard displaySize.width > 0, displaySize.height > 0,
              imagePixelSize.width > 0, imagePixelSize.height > 0,
              rect.minX.isFinite, rect.minY.isFinite, rect.maxX.isFinite, rect.maxY.isFinite else {
            return nil
        }
        let visible = rect.standardized.intersection(displayBounds)
        guard !visible.isNull, !visible.isEmpty else { return nil }
        let x = imagePixelSize.width / displaySize.width
        let y = imagePixelSize.height / displaySize.height
        let left = max(0, (visible.minX * x).rounded(.down))
        let top = max(0, (visible.minY * y).rounded(.down))
        let right = min(imagePixelSize.width, (visible.maxX * x).rounded(.up))
        let bottom = min(imagePixelSize.height, (visible.maxY * y).rounded(.up))
        guard left < right, top < bottom else { return nil }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    func displayRect(forPixels rect: CGRect) -> CGRect {
        let x = displaySize.width / imagePixelSize.width
        let y = displaySize.height / imagePixelSize.height
        return CGRect(x: rect.minX * x, y: rect.minY * y, width: rect.width * x, height: rect.height * y)
    }

    /// Round an already native-pixel-aligned rectangle for the destination
    /// context. Ignore round-trip floating-point noise at integer boundaries.
    static func wholeDevicePixels(_ rect: CGRect, in context: CGContext) -> CGRect {
        let device = context.convertToDeviceSpace(rect).standardized
        func stable(_ value: CGFloat) -> CGFloat {
            let integer = value.rounded()
            let tolerance = max(1, abs(value)) * CGFloat.ulpOfOne * 16
            return abs(integer - value) <= tolerance ? integer : value
        }
        let left = stable(device.minX).rounded(.down)
        let top = stable(device.minY).rounded(.down)
        let right = stable(device.maxX).rounded(.up)
        let bottom = stable(device.maxY).rounded(.up)
        let rounded = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        return context.convertToUserSpace(rounded).standardized
    }
}

/// This tile contains no data from the screenshot, annotations or user settings.
/// Its fixed display-coordinate phase is the same in preview and in any crop.
enum PrivacyMosaic {
    private static let slate: [(UInt8, UInt8, UInt8)] = [
        (47, 55, 66), (57, 67, 78), (68, 78, 90),
        (80, 90, 102), (93, 103, 114), (109, 118, 128),
    ]
    private static let tileSide = 16
    private static let tile: CGImage? = {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(tileSide * tileSide * 4)
        for y in 0..<tileSide {
            for x in 0..<tileSide {
                // Fixed deterministic tile variation. No base-image seed or per-pixel sampling.
                var index = (UInt32(x) &* 0x7feb352d) ^ (UInt32(y) &* 0x846ca68b)
                index ^= index >> 16
                index = index &* 0x45d9f3b
                index ^= index >> 16
                let (r, g, b) = slate[Int(index % UInt32(slate.count))]
                bytes.append(contentsOf: [r, g, b, 255])
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(
            width: tileSide, height: tileSide, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: tileSide * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }()

    static func draw(in rect: CGRect, level: RedactLevel, context: CGContext) {
        context.saveGState()
        context.setAlpha(1)
        context.setBlendMode(.copy)
        context.setShouldAntialias(false)
        context.setShadow(offset: .zero, blur: 0, color: nil)

        // Stay opaque even if the decorative texture can't be constructed.
        context.setFillColor(CGColor(srgbRed: 0.27, green: 0.31, blue: 0.35, alpha: 1))
        context.fill(rect)
        if let tile {
            context.clip(to: rect)
            context.interpolationQuality = .none
            let tileLength = CGFloat(tileSide) * level.mosaicScale
            // Position cached tiles explicitly. CGContext's implicit tiling can
            // re-phase to the destination clip, shifting cropped output relative
            // to the full-screen preview. These origins are display-global.
            let firstColumn = Int((rect.minX / tileLength).rounded(.down))
            let pastColumn = Int((rect.maxX / tileLength).rounded(.up))
            let firstRow = Int((rect.minY / tileLength).rounded(.down))
            let pastRow = Int((rect.maxY / tileLength).rounded(.up))
            context.scaleBy(x: 1, y: -1)
            for row in firstRow..<pastRow {
                for column in firstColumn..<pastColumn {
                    context.draw(tile, in: CGRect(
                        x: CGFloat(column) * tileLength,
                        y: -CGFloat(row + 1) * tileLength,
                        width: tileLength, height: tileLength
                    ))
                }
            }
        }
        context.restoreGState()
    }

    static func drawSolid(in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.setAlpha(1)
        context.setBlendMode(.copy)
        context.setShouldAntialias(false)
        context.setShadow(offset: .zero, blur: 0, color: nil)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(rect)
        context.restoreGState()
    }
}
