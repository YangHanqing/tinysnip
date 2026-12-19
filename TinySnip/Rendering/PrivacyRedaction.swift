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

/// A single coarse color for each cover, never a per-tile measurement.
struct PrivacyCoverTone {
    let red: Int
    let green: Int
    let blue: Int

    static let neutral = PrivacyCoverTone(red: 176, green: 176, blue: 176)

    func pixel(delta: Int) -> (UInt8, UInt8, UInt8) {
        func component(_ value: Int) -> UInt8 {
            UInt8(clamping: max(9, min(246, value)) + delta)
        }
        return (component(red), component(green), component(blue))
    }

    var opaqueColor: CGColor {
        let (r, g, b) = pixel(delta: 0)
        return CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
    }
}

/// Reads only single native pixels that stay visible in this export. Filtering
/// against all outward-rounded covers also excludes overlapping and adjacent
/// masks. No resampling kernel can reach back into a protected rectangle.
struct PrivacyCoverToneSampler {
    let image: CGImage
    let visiblePixels: CGRect
    let coveredPixels: [CGRect]

    func tone(around pixels: CGRect) -> PrivacyCoverTone {
        let visibleCover = pixels.intersection(visiblePixels)
        guard !visibleCover.isEmpty, !visibleCover.isNull,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let pixel = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                    bytesPerRow: 4, space: space,
                                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue |
                                        CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = pixel.data?.assumingMemoryBound(to: UInt8.self) else { return .neutral }

        pixel.interpolationQuality = .none
        pixel.setBlendMode(.copy)
        var samples: [(luma: Int, tone: PrivacyCoverTone)] = []
        func sample(x: CGFloat, y: CGFloat) {
            let point = CGPoint(x: x.rounded(.down), y: y.rounded(.down))
            let center = CGPoint(x: point.x + 0.5, y: point.y + 0.5)
            guard visiblePixels.contains(center),
                  !coveredPixels.contains(where: { $0.contains(center) }),
                  let source = image.cropping(to: CGRect(origin: point, size: CGSize(width: 1, height: 1))) else { return }
            pixel.draw(source, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            guard bytes[3] == 255 else { return }
            let r = Int(bytes[0]), g = Int(bytes[1]), b = Int(bytes[2])
            func coarse(_ value: Int) -> Int { ((value + 4) / 8) * 8 }
            samples.append((r * 3 + g * 6 + b, PrivacyCoverTone(red: coarse(r), green: coarse(g), blue: coarse(b))))
        }

        for fraction in [CGFloat(0.2), 0.5, 0.8] {
            let x = visibleCover.minX + visibleCover.width * fraction
            let y = visibleCover.minY + visibleCover.height * fraction
            sample(x: x, y: visibleCover.minY - 3)
            sample(x: x, y: visibleCover.maxY + 2)
            sample(x: visibleCover.minX - 3, y: y)
            sample(x: visibleCover.maxX + 2, y: y)
        }
        // Use a representative luminance without mixing in a stray pixel
        // from a nearby glyph. No usable surround means neutral opaque fill.
        return samples.sorted { $0.luma < $1.luma }.dropFirst(samples.count / 2).first?.tone ?? .neutral
    }
}

/// Both covers replace the raster with an opaque fill before drawing any
/// synthetic detail. Frost's alpha is only relative to that replacement fill.
enum PrivacyCoverRenderer {
    private typealias RGBA = (UInt8, UInt8, UInt8, UInt8)
    private static let mosaicSide = 16
    private static let mosaicDeltas = [-12, -8, -4, 0, 4, 8]

    // Static highlight/shadow tiles are reused independently of the sampled tone.
    private static let frostSide = 192
    private static let frostLight = makeFrostedTile(sheen: 9, grain: 1)
    private static let frostMedium = makeFrostedTile(sheen: 14, grain: 2)
    private static let frostHeavy = makeFrostedTile(sheen: 20, grain: 3)

    private static func makeFrostedTile(sheen: Double, grain: Int) -> CGImage? {
        let tau = Double.pi * 2
        return makeTile(side: frostSide) { x, y in
            let u = Double(x) / Double(frostSide), v = Double(y) / Double(frostSide)
            let diffuse = 0.64 * cos((u + v) * tau) + 0.36 * sin((u - 2 * v) * tau)
            let fleck = Int(textureHash(x, y) % UInt32(2 * grain + 1)) - grain
            let delta = Int((diffuse * sheen).rounded()) + fleck
            let shade: UInt8 = delta < 0 ? 0 : 255
            return (shade, shade, shade, UInt8(clamping: abs(delta)))
        }
    }

    private static func textureHash(_ x: Int, _ y: Int) -> UInt32 {
        var index = (UInt32(x) &* 0x7feb352d) ^ (UInt32(y) &* 0x846ca68b)
        index ^= index >> 16
        index = index &* 0x45d9f3b
        index ^= index >> 16
        return index
    }

    private static func makeTile(side: Int, pixel: (Int, Int) -> RGBA) -> CGImage? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let (r, g, b, alpha) = pixel(x, y)
                bytes.append(r)
                bytes.append(g)
                bytes.append(b)
                bytes.append(alpha)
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

    static func draw(style: RedactStyle, in rect: CGRect, level: RedactLevel,
                     tone: PrivacyCoverTone = .neutral, context: CGContext) {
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
            fallback = tone.opaqueColor
        case .mosaic:
            tile = makeTile(side: mosaicSide) { x, y in
                let delta = mosaicDeltas[Int(textureHash(x, y) % UInt32(mosaicDeltas.count))]
                let (r, g, b) = tone.pixel(delta: delta)
                return (r, g, b, 255)
            }
            tileLength = CGFloat(mosaicSide) * level.mosaicScale
            fallback = tone.opaqueColor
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
        // Blend frosting only onto the opaque replacement just drawn above.
        // Do not copy the translucent texture directly onto the destination.
        if style == .blur { context.setBlendMode(.normal) }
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
