import CoreImage
import CoreGraphics
import Foundation

/// Lazily computes and caches full-screen Gaussian blur and mosaic `CGImage` variants so
/// live preview and exported PNG output stay pixel-identical without re-filtering on every frame.
final class EffectImageCache: @unchecked Sendable {
    private let baseImage: CGImage
    private let displayScale: CGFloat
    private let lock = NSLock()
    private var cachedBlur: CGImage?
    private var cachedMosaic: CGImage?

    private static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

    init(baseImage: CGImage, displayScale: CGFloat) {
        self.baseImage = baseImage
        self.displayScale = max(1, displayScale)
    }

    func image(for style: RedactStyle) -> CGImage? {
        switch style {
        case .blur: return blurredImage()
        case .mosaic: return mosaicImage()
        }
    }

    func blurredImage() -> CGImage? {
        lock.withLock {
            if let cachedBlur { return cachedBlur }
            let ciInput = CIImage(cgImage: baseImage)
            let extent = ciInput.extent

            let clamped = ciInput.clampedToExtent()
            guard let blur = CIFilter(name: "CIGaussianBlur") else { return nil }
            blur.setValue(clamped, forKey: kCIInputImageKey)
            blur.setValue(12.0 * displayScale, forKey: kCIInputRadiusKey)
            guard let blurredOutput = blur.outputImage?.cropped(to: extent) else { return nil }

            // Subtle frosted-glass veil so blur remains discernible even over flat regions.
            let finalCI: CIImage
            if let veil = CIFilter(name: "CIConstantColorGenerator", parameters: [
                kCIInputColorKey: CIColor(red: 1, green: 1, blue: 1, alpha: 0.08)
            ])?.outputImage?.cropped(to: extent),
               let composite = CIFilter(name: "CISourceOverCompositing", parameters: [
                   kCIInputImageKey: veil,
                   kCIInputBackgroundImageKey: blurredOutput
               ])?.outputImage?.cropped(to: extent) {
                finalCI = composite
            } else {
                finalCI = blurredOutput
            }

            let rendered = Self.sharedCIContext.createCGImage(finalCI, from: extent)
            cachedBlur = rendered
            return rendered
        }
    }

    func mosaicImage() -> CGImage? {
        lock.withLock {
            if let cachedMosaic { return cachedMosaic }
            let ciInput = CIImage(cgImage: baseImage)
            let extent = ciInput.extent

            let clamped = ciInput.clampedToExtent()
            guard let pixellate = CIFilter(name: "CIPixellate") else { return nil }
            pixellate.setValue(clamped, forKey: kCIInputImageKey)
            pixellate.setValue(max(8.0, 12.0 * displayScale), forKey: kCIInputScaleKey)
            pixellate.setValue(CIVector(x: 0, y: 0), forKey: kCIInputCenterKey)
            guard let output = pixellate.outputImage?.cropped(to: extent) else { return nil }

            let rendered = Self.sharedCIContext.createCGImage(output, from: extent)
            cachedMosaic = rendered
            return rendered
        }
    }
}
