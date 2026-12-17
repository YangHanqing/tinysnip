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

/// Both textures are opaque, and their only inputs are the style, its
/// appearance level and display coordinates. The captured image cannot
/// enter this path, even when different kinds of covers overlap.
enum PrivacyCoverRenderer {
    private typealias RGB = (UInt8, UInt8, UInt8)

    private static let slate: [RGB] = [
        (47, 55, 66), (57, 67, 78), (68, 78, 90),
        (80, 90, 102), (93, 103, 114), (109, 118, 128),
    ]
    private static let mosaicSide = 16
    private static let mosaic = makeTile(side: mosaicSide) { x, y in
        slate[Int(textureHash(x, y) % UInt32(slate.count))]
    }

    // Tile-sized static data, not a bitmap of the screenshot. Periodic soft
    // highlights and restrained grain suggest frosted glass, without letting
    // any colors, contrast or glyph shapes through. Strength is purely visual.
    private static let frostSide = 192
    private static let frostLight = makeFrostedTile(base: (181, 196, 204), sheen: 13, grain: 2)
    private static let frostMedium = makeFrostedTile(base: (157, 177, 190), sheen: 17, grain: 3)
    private static let frostHeavy = makeFrostedTile(base: (130, 154, 171), sheen: 19, grain: 4)

    private static func makeFrostedTile(base: RGB, sheen: Double, grain: Int) -> CGImage? {
        let tau = Double.pi * 2
        func channel(_ initial: UInt8, delta: Int) -> UInt8 {
            UInt8(clamping: Int(initial) + delta)
        }
        return makeTile(side: frostSide) { x, y in
            let u = Double(x) / Double(frostSide), v = Double(y) / Double(frostSide)
            let diffuse = 0.64 * cos((u + v) * tau) + 0.36 * sin((u - 2 * v) * tau)
            let fleck = Int(textureHash(x, y) % UInt32(2 * grain + 1)) - grain
            let delta = Int((diffuse * sheen).rounded()) + fleck
            return (channel(base.0, delta: delta), channel(base.1, delta: delta), channel(base.2, delta: delta))
        }
    }

    private static func textureHash(_ x: Int, _ y: Int) -> UInt32 {
        var index = (UInt32(x) &* 0x7feb352d) ^ (UInt32(y) &* 0x846ca68b)
        index ^= index >> 16
        index = index &* 0x45d9f3b
        index ^= index >> 16
        return index
    }

    private static func makeTile(side: Int, pixel: (Int, Int) -> RGB) -> CGImage? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let (r, g, b) = pixel(x, y)
                bytes.append(r)
                bytes.append(g)
                bytes.append(b)
                bytes.append(255)
            }
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: side * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }

    static func draw(style: RedactStyle, in rect: CGRect, level: RedactLevel, context: CGContext) {
        let tile: CGImage?
        let tileLength: CGFloat
        let fallback: CGColor
        switch style {
        case .blur:
            switch level {
            case .light: tile = frostLight
            case .medium: tile = frostMedium
            case .heavy: tile = frostHeavy
            }
            tileLength = CGFloat(frostSide)
            fallback = CGColor(srgbRed: 0.62, green: 0.69, blue: 0.74, alpha: 1)
        case .mosaic:
            tile = mosaic
            tileLength = CGFloat(mosaicSide) * level.mosaicScale
            fallback = CGColor(srgbRed: 0.27, green: 0.31, blue: 0.35, alpha: 1)
        case .solidCover:
            tile = nil
            tileLength = 0
            fallback = CGColor(gray: 0, alpha: 1)
        }
        context.saveGState()
        defer { context.restoreGState() }
        context.setAlpha(1)
        context.setBlendMode(.copy)
        context.setShouldAntialias(false)
        context.setShadow(offset: .zero, blur: 0, color: nil)

        // An unavailable texture still leaves a full opaque cover. The fill
        // also keeps rounded rasterization at a shared tile edge opaque.
        context.setFillColor(fallback)
        context.fill(rect)
        guard let tile else { return }

        context.clip(to: rect)
        context.interpolationQuality = .none
        let visible = rect.intersection(context.boundingBoxOfClipPath)
        guard !visible.isEmpty, !visible.isNull else { return }
        // Explicit display-global tile origins avoid changing phase when the
        // destination clip (e.g. export or preview dirty rect) changes.
        let firstColumn = Int((visible.minX / tileLength).rounded(.down))
        let pastColumn = Int((visible.maxX / tileLength).rounded(.up))
        let firstRow = Int((visible.minY / tileLength).rounded(.down))
        let pastRow = Int((visible.maxY / tileLength).rounded(.up))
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
}
