import CoreGraphics
import ImageIO
import XCTest
@testable import TinySnip

@MainActor
final class TextRedactionPrivacyTests: XCTestCase {
    private let originalRegion = CGRect(x: 10, y: 12, width: 80, height: 50)

    func testPendingAndUnresolvedRedactionBlockOutputUntilExplicitDiscard() {
        let session = CaptureSessionState(redactTextOnly: true)
        session.textRedactMarquee = originalRegion
        XCTAssertTrue(session.imageDeliveryBlockedByRedaction)
        XCTAssertTrue(session.beginTextRedaction(in: originalRegion))
        XCTAssertTrue(session.imageDeliveryBlockedByRedaction)
        XCTAssertTrue(session.visibleStatusBanner?.canCancelOCR == true)
        XCTAssertFalse(session.resolveTextRedaction(.coverTextRedactionRegion))

        session.textRedactMarquee = nil
        session.markTextRedactionUnresolved("synthetic recognition failure")
        session.statusMessage = nil // Subsequent ordinary edits may clear their own status.
        XCTAssertTrue(session.imageDeliveryBlockedByRedaction)
        XCTAssertEqual(session.visibleStatusBanner?.retryAction, .redactText)
        XCTAssertFalse(session.beginTextRedaction(in: originalRegion.offsetBy(dx: 1, dy: 0)))
        XCTAssertTrue(session.resolveTextRedaction(.discardTextRedaction))
        XCTAssertFalse(session.imageDeliveryBlockedByRedaction)
    }

    func testRetryAndSuccessfulOCRAllowOutputWithoutReview() {
        let session = CaptureSessionState()
        XCTAssertTrue(session.beginTextRedaction(in: originalRegion))
        session.markTextRedactionUnresolved("synthetic cancellation")
        XCTAssertTrue(session.beginTextRedaction(in: originalRegion))
        session.completeTextRedaction(with: [
            Annotation(kind: .redact(style: .mosaic, rect: originalRegion.insetBy(dx: 4, dy: 4)))
        ])
        XCTAssertFalse(session.imageDeliveryBlockedByRedaction)
        XCTAssertNil(session.visibleStatusBanner)
        XCTAssertEqual(session.annotations.count, 1)

        // A stale success cannot clear a later unresolved request.
        XCTAssertTrue(session.beginTextRedaction(in: originalRegion))
        session.markTextRedactionUnresolved("synthetic failure")
        session.completeTextRedaction(with: [])
        XCTAssertTrue(session.imageDeliveryBlockedByRedaction)
        XCTAssertTrue(session.beginTextRedaction(in: originalRegion))
        session.completeTextRedaction(with: []) // Existing annotations already cover the recognized lines.
        XCTAssertFalse(session.imageDeliveryBlockedByRedaction)
    }

    func testSolidFallbackUsesTheWholeOriginalRegionAfterSelectionChanges() {
        let session = CaptureSessionState()
        session.enterEditing(with: originalRegion)
        XCTAssertTrue(session.beginTextRedaction(in: originalRegion))
        session.markTextRedactionUnresolved("synthetic timeout")
        session.selectionRect = originalRegion.insetBy(dx: 10, dy: 6)
        XCTAssertTrue(session.resolveTextRedaction(.coverTextRedactionRegion))
        XCTAssertFalse(session.imageDeliveryBlockedByRedaction)
        guard case .redact(.solidCover, _, let covered) = session.annotations.first?.kind else {
            return XCTFail("Expected an opaque annotation")
        }
        XCTAssertEqual(covered, originalRegion)
    }

    func testPartialOverlapDoesNotSuppressMissingCoverageAndBadGeometryIsNotComplete() throws {
        let frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        let line = OCRService.RecognizedLine(text: "Synthetic line", boundingBox: CGRect(x: 0.10, y: 0.50, width: 0.80, height: 0.20))
        let full = OCRService.textRedactionPlan(from: [line], croppedDisplayRect: frame, selectionRect: frame)
        XCTAssertTrue(full.coversRecognizedLines)
        let candidate = try XCTUnwrap(full.rects.first)
        let mostlyCovered = CGRect(x: candidate.minX, y: candidate.minY, width: candidate.width * 0.9, height: candidate.height)
        let partialOverlap = OCRService.textRedactionPlan(from: [line], croppedDisplayRect: frame, selectionRect: frame,
                                                          existingRedactions: [mostlyCovered])
        XCTAssertEqual(partialOverlap.rects, [candidate])
        let contained = OCRService.textRedactionPlan(from: [line], croppedDisplayRect: frame, selectionRect: frame,
                                                     existingRedactions: [candidate])
        XCTAssertTrue(contained.coversRecognizedLines)
        XCTAssertTrue(contained.rects.isEmpty)

        let unmappedLine = OCRService.RecognizedLine(text: "Another synthetic line", boundingBox: .zero)
        let incomplete = OCRService.textRedactionPlan(from: [line, unmappedLine], croppedDisplayRect: frame, selectionRect: frame)
        XCTAssertEqual(incomplete.rects, [candidate])
        XCTAssertFalse(incomplete.coversRecognizedLines)
    }

    func testFrostedGlassTouchesEveryNativePixelInAnOpaquePNG() throws {
        let base = try syntheticBrightImage()
        let region = CGRect(x: 2.2, y: 2.2, width: 4.2, height: 4.2)
        let rendered = try XCTUnwrap(AnnotationRenderer.renderCompositeImage(
            baseImage: base, displaySize: CGSize(width: 8, height: 8),
            selectionRect: CGRect(x: 0, y: 0, width: 8, height: 8),
            annotations: [Annotation(kind: .redact(style: .blur, rect: region))]
        ))
        let data = try XCTUnwrap(AnnotationRenderer.pngData(from: rendered, backingScale: 1))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let exported = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        for y in 2...6 {
            for x in 2...6 {
                let pixel = rgba(in: exported, x: x, y: y)
                XCTAssertEqual(pixel.last, 255)
                XCTAssertNotEqual(pixel, [255, 255, 255, 255])
            }
        }
        XCTAssertEqual(rgba(in: exported, x: 0, y: 0), [255, 255, 255, 255])
    }

    func testSolidCoverCannotBeOverwrittenByAnOverlappingEffect() throws {
        let base = try syntheticBrightImage()
        let frame = CGRect(x: 0, y: 0, width: 8, height: 8)
        let rendered = try XCTUnwrap(AnnotationRenderer.renderCompositeImage(
            baseImage: base, displaySize: frame.size, selectionRect: frame,
            annotations: [Annotation(kind: .redact(style: .solidCover, rect: frame.insetBy(dx: 2, dy: 2))),
                          Annotation(kind: .redact(style: .mosaic, rect: frame))]
        ))
        let patternOnly = try XCTUnwrap(AnnotationRenderer.renderCompositeImage(
            baseImage: base, displaySize: frame.size, selectionRect: frame,
            annotations: [Annotation(kind: .redact(style: .mosaic, rect: frame))]
        ))
        XCTAssertEqual(rgba(in: rendered, x: 4, y: 4), [0, 0, 0, 255])
        let outsideSolid = rgba(in: rendered, x: 0, y: 0)
        XCTAssertEqual(outsideSolid, rgba(in: patternOnly, x: 0, y: 0))
        XCTAssertNotEqual(outsideSolid, [255, 255, 255, 255], "Check that the opaque pattern actually ran")
    }

    private func syntheticBrightImage() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        return try XCTUnwrap(context.makeImage())
    }

    private func rgba(in image: CGImage, x: Int, y: Int) -> [UInt8] {
        guard let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return [] }
        var result: [UInt8] = [0, 0, 0, 0]
        result.withUnsafeMutableBytes { bytes in
            let info = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                    bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)
            context?.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return result
    }
}
