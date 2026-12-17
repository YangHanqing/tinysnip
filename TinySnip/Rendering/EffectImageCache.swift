import CoreImage
import CoreGraphics
import Foundation

/// Caches Frosted Glass at the latest privacy geometry only. Opaque patterns
/// never use this cache or the source image. The underlying image is held once
/// per capture so the normal screenshot remains available outside annotations.
final class EffectImageCache: @unchecked Sendable {
    private let baseImage: CGImage
    private let displayScale: CGFloat
    private let lock = NSLock()
    private var protectedPixels: [CGRect] = []
    private var sanitizedSource: CIImage?
    private var didPrepareSource = false
    private var blurImages: [RedactLevel: CGImage] = [:]

    private static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

    var pixelSize: CGSize { CGSize(width: baseImage.width, height: baseImage.height) }

    init(baseImage: CGImage, displayScale: CGFloat) {
        self.baseImage = baseImage
        self.displayScale = max(1, displayScale)
    }

    func updatePrivacyCoverage(_ pixels: [CGRect]) {
        lock.withLock { updatePrivacyCoverageLocked(pixels) }
    }

    func blurredImage(level: RedactLevel = .medium, protecting pixels: [CGRect] = []) -> CGImage? {
        lock.withLock {
            // Check under the same lock as retrieval: a different draw must not
            // accidentally reuse either the unmasked or the wrong masked image.
            updatePrivacyCoverageLocked(pixels)
            if let existing = blurImages[level] { return existing }
            if !didPrepareSource {
                sanitizedSource = makeSanitizedSource()
                didPrepareSource = true
            }
            guard let sanitizedSource, let rendered = renderBlurredImage(sanitizedSource, level: level) else {
                return nil
            }
            blurImages[level] = rendered
            return rendered
        }
    }

    private func updatePrivacyCoverageLocked(_ pixels: [CGRect]) {
        guard pixels != protectedPixels else { return }
        protectedPixels = pixels
        sanitizedSource = nil
        didPrepareSource = false
        blurImages.removeAll(keepingCapacity: true)
    }

    private func makeSanitizedSource() -> CIImage? {
        let input = CIImage(cgImage: baseImage)
        guard !protectedPixels.isEmpty else { return input }

        // One grayscale union mask instead of a per-rectangle chain or a full
        // RGB copy. Integer source-pixel coverage exists before any blur kernel
        // can sample a pixel, including for a neighboring nonoverlapping blur.
        guard let mask = CGContext(
            data: nil, width: baseImage.width, height: baseImage.height,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        mask.setShouldAntialias(false)
        mask.setFillColor(CGColor(gray: 0, alpha: 1))
        mask.fill(input.extent)
        mask.setFillColor(CGColor(gray: 1, alpha: 1))
        let height = CGFloat(baseImage.height)
        for pixels in protectedPixels {
            mask.fill(CGRect(x: pixels.minX, y: height - pixels.maxY, width: pixels.width, height: pixels.height))
        }
        guard let maskImage = mask.makeImage() else { return nil }
        let ciMask = CIImage(cgImage: maskImage, options: [.colorSpace: NSNull()])
        let neutral = CIImage(color: CIColor(red: 0.27, green: 0.31, blue: 0.35, alpha: 1)).cropped(to: input.extent)
        return CIFilter(name: "CIBlendWithMask", parameters: [
            kCIInputImageKey: neutral,
            kCIInputBackgroundImageKey: input,
            kCIInputMaskImageKey: ciMask,
        ])?.outputImage?.cropped(to: input.extent)
    }

    private func renderBlurredImage(_ source: CIImage, level: RedactLevel) -> CGImage? {
        let extent = source.extent
        let clamped = source.clampedToExtent()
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
}
