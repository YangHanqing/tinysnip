import CoreImage
import CoreGraphics
import Foundation

/// Lazily computes and caches full-screen Gaussian blur and mosaic `CGImage` variants so
/// live preview and exported PNG output stay pixel-identical without re-filtering on every frame.
final class EffectImageCache: @unchecked Sendable {
    private struct CacheKey: Hashable, Sendable {
        let style: RedactStyle
        let level: RedactLevel
    }

    private let baseImage: CGImage
    private let displayScale: CGFloat
    private let lock = NSLock()
    private var cache: [CacheKey: CGImage] = [:]

    private static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

    init(baseImage: CGImage, displayScale: CGFloat) {
        self.baseImage = baseImage
        self.displayScale = max(1, displayScale)
    }

    func image(for style: RedactStyle, level: RedactLevel = .medium) -> CGImage? {
        let key = CacheKey(style: style, level: level)
        return lock.withLock {
            if let cached = cache[key] {
                return cached
            }
            let rendered: CGImage? = switch style {
            case .blur: renderBlurredImage(level: level)
            case .mosaic: renderMosaicImage(level: level)
            case .solidCover: nil
            }
            if let rendered {
                cache[key] = rendered
            }
            return rendered
        }
    }

    func blurredImage(level: RedactLevel = .medium) -> CGImage? {
        image(for: .blur, level: level)
    }

    func mosaicImage(level: RedactLevel = .medium) -> CGImage? {
        image(for: .mosaic, level: level)
    }

    private func renderBlurredImage(level: RedactLevel) -> CGImage? {
        let ciInput = CIImage(cgImage: baseImage)
        let extent = ciInput.extent

        let clamped = ciInput.clampedToExtent()
        guard let blur = CIFilter(name: "CIGaussianBlur") else { return nil }
        blur.setValue(clamped, forKey: kCIInputImageKey)
        blur.setValue(level.blurRadius * displayScale, forKey: kCIInputRadiusKey)
        guard let blurredOutput = blur.outputImage?.cropped(to: extent) else { return nil }

        // Subtle frosted-glass veil so blur remains discernible even over flat regions.
        let finalCI: CIImage
        if let veil = CIFilter(name: "CIConstantColorGenerator", parameters: [
            kCIInputColorKey: CIColor(red: 1, green: 1, blue: 1, alpha: level.blurVeilAlpha)
        ])?.outputImage?.cropped(to: extent),
           let composite = CIFilter(name: "CISourceOverCompositing", parameters: [
               kCIInputImageKey: veil,
               kCIInputBackgroundImageKey: blurredOutput
           ])?.outputImage?.cropped(to: extent) {
            finalCI = composite
        } else {
            finalCI = blurredOutput
        }

        return Self.sharedCIContext.createCGImage(finalCI, from: extent)
    }

    private func renderMosaicImage(level: RedactLevel) -> CGImage? {
        let ciInput = CIImage(cgImage: baseImage)
        let extent = ciInput.extent

        let clamped = ciInput.clampedToExtent()
        guard let pixellate = CIFilter(name: "CIPixellate") else { return nil }
        pixellate.setValue(clamped, forKey: kCIInputImageKey)
        pixellate.setValue(max(3.0, level.mosaicScale * displayScale), forKey: kCIInputScaleKey)
        pixellate.setValue(CIVector(x: 0, y: 0), forKey: kCIInputCenterKey)
        guard let output = pixellate.outputImage?.cropped(to: extent) else { return nil }

        return Self.sharedCIContext.createCGImage(output, from: extent)
    }
}
