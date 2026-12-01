import AppKit
import ImageIO
import XCTest
@testable import TinySnip

@MainActor
final class CaptureAndRenderingTests: XCTestCase {
    func testDisplayGeometryMixedDPIAndRetinaMapping() {
        // Primary Retina display (1440x900 pt @ 2x = 2880x1800 px)
        let primaryFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        // Secondary 1x display placed to the right of primary in AppKit coordinates
        let secondaryFrame = CGRect(x: 1440, y: 120, width: 1920, height: 1080)

        // Window on secondary display in CG global coordinates (origin top-left of primary)
        let cgWindow = CGRect(x: 1540, y: 100, width: 600, height: 400)
        let appKitWindow = DisplayGeometry.cgGlobalToAppKit(cgWindow, primaryDisplayHeight: primaryFrame.height)
        XCTAssertEqual(appKitWindow, CGRect(x: 1540, y: 400, width: 600, height: 400))

        let localOnSecondary = DisplayGeometry.appKitToFlippedLocal(appKitWindow, screenFrame: secondaryFrame)
        XCTAssertEqual(localOnSecondary, CGRect(x: 100, y: 400, width: 600, height: 400))

        let retinaPixelRect = DisplayGeometry.localRectToPixelRect(
            CGRect(x: 100, y: 200, width: 320, height: 180),
            displaySize: primaryFrame.size,
            imagePixelSize: CGSize(width: 2880, height: 1800)
        )
        XCTAssertEqual(retinaPixelRect, CGRect(x: 200, y: 400, width: 640, height: 360))

        let nonRetinaPixelRect = DisplayGeometry.localRectToPixelRect(
            localOnSecondary,
            displaySize: secondaryFrame.size,
            imagePixelSize: CGSize(width: 1920, height: 1080)
        )
        XCTAssertEqual(nonRetinaPixelRect, CGRect(x: 100, y: 400, width: 600, height: 400))
    }

    func testAnnotationWorkflowShiftConstraintsMoveDeleteAndUndo() {
        let session = CaptureSessionState()
        let initialSelection = CGRect(x: 80, y: 60, width: 500, height: 340)
        session.enterEditing(with: initialSelection)

        let arrow = Annotation(kind: .arrow(
            start: CGPoint(x: 100, y: 100),
            end: CGPoint(x: 220, y: 180),
            color: .red,
            lineWidth: 3.5
        ))
        let squareRect = Annotation.constrainedRect(
            from: CGPoint(x: 250, y: 120),
            to: CGPoint(x: 360, y: 170),
            square: true
        )
        XCTAssertEqual(squareRect.width, squareRect.height)
        XCTAssertEqual(squareRect.width, 110)

        let square = Annotation(kind: .shape(kind: .rectangle, rect: squareRect, color: .blue, lineWidth: 3.5))
        let text = Annotation(kind: .text(origin: CGPoint(x: 120, y: 260), text: "测试标注", color: .green, fontSize: 18))

        session.commitAnnotation(arrow)
        session.commitAnnotation(square)
        session.commitAnnotation(text)
        XCTAssertEqual(session.annotations.count, 3)

        // Hit-test and move the first annotation
        XCTAssertEqual(session.topAnnotation(at: CGPoint(x: 160, y: 140))?.id, arrow.id)
        session.pushUndoSnapshot()
        session.moveAnnotation(id: arrow.id, by: CGPoint(x: 30, y: 20))
        if case let .arrow(start, end, _, _) = session.annotations[0].kind {
            XCTAssertEqual(start, CGPoint(x: 130, y: 120))
            XCTAssertEqual(end, CGPoint(x: 250, y: 200))
        } else {
            XCTFail("Expected arrow")
        }

        // Delete the first annotation
        session.deleteAnnotation(id: arrow.id)
        XCTAssertEqual(session.annotations.count, 2)
        XCTAssertFalse(session.annotations.contains { $0.id == arrow.id })

        // Undo reverts deletion without touching selectionRect
        XCTAssertTrue(session.undo())
        XCTAssertEqual(session.annotations.count, 3)
        XCTAssertEqual(session.selectionRect, initialSelection)

        // Undo reverts move
        XCTAssertTrue(session.undo())
        if case let .arrow(start, _, _, _) = session.annotations[0].kind {
            XCTAssertEqual(start, CGPoint(x: 100, y: 100))
        } else {
            XCTFail("Expected arrow")
        }
        XCTAssertEqual(session.selectionRect, initialSelection)
    }

    func testCompositeRenderingMixedRedactionsAndPNGSave() throws {
        // High-contrast checkerboard image (800x600 px on 400x300 pt @2x)
        let displaySize = CGSize(width: 400, height: 300)
        let pixelSize = CGSize(width: 800, height: 600)
        let baseImage = makeCheckerboardImage(width: Int(pixelSize.width), height: Int(pixelSize.height))
        let cache = EffectImageCache(baseImage: baseImage, displayScale: 2.0)

        let selection = CGRect(x: 40, y: 30, width: 320, height: 220)
        let blurRect = CGRect(x: 60, y: 50, width: 100, height: 80)
        let mosaicRect = CGRect(x: 200, y: 50, width: 100, height: 80)
        let annotations = [
            Annotation(kind: .redact(style: .blur, rect: blurRect)),
            Annotation(kind: .redact(style: .mosaic, rect: mosaicRect)),
            Annotation(kind: .shape(kind: .ellipse, rect: CGRect(x: 90, y: 150, width: 70, height: 70), color: .red, lineWidth: 4)),
            Annotation(kind: .arrow(start: CGPoint(x: 180, y: 190), end: CGPoint(x: 310, y: 190), color: .green, lineWidth: 4)),
            Annotation(kind: .brush(points: [CGPoint(x: 80, y: 220), CGPoint(x: 140, y: 230), CGPoint(x: 210, y: 225)], color: .blue, lineWidth: 3.5)),
            Annotation(kind: .text(origin: CGPoint(x: 220, y: 155), text: "混排 Text", color: .orange, fontSize: 18))
        ]

        guard let composite = AnnotationRenderer.renderCompositeImage(
            baseImage: baseImage,
            displaySize: displaySize,
            selectionRect: selection,
            annotations: annotations,
            effectCache: cache
        ) else {
            return XCTFail("Composite rendering returned nil")
        }

        XCTAssertEqual(composite.width, 640)
        XCTAssertEqual(composite.height, 440)

        // Verify blur and mosaic actually alter the checkerboard pixels relative to raw cropped image
        let rawCropped = baseImage.cropping(to: CGRect(x: 80, y: 60, width: 640, height: 440))!
        let blurSamples = [(70, 70), (90, 80), (110, 95)].map {
            (samplePixelRGB(composite, x: $0.0, y: $0.1), samplePixelRGB(rawCropped, x: $0.0, y: $0.1))
        }
        XCTAssertTrue(blurSamples.contains { $0.0 != $0.1 }, "Expected blur region pixels to differ from raw background")

        let mosaicSamples = stride(from: 324, to: 420, by: 4).map { x in
            (samplePixelRGB(composite, x: x, y: 70), samplePixelRGB(rawCropped, x: x, y: 70))
        }
        XCTAssertTrue(mosaicSamples.contains { $0.0 != $0.1 }, "Expected mosaic region pixels to differ from raw background")

        // Save PNG to temp directory and check DPI + reloadability
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("tinysnip-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let outURL = tempDir.appendingPathComponent("output.png")
        try DeliveryService.savePNG(composite, backingScale: 2.0, to: outURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outURL.path))

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(outURL as CFURL, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, 640)
        XCTAssertEqual(props[kCGImagePropertyPixelHeight] as? Int, 440)
        XCTAssertEqual(props[kCGImagePropertyDPIWidth] as? Double ?? 0, 144, accuracy: 1.0)

        // Verify graceful failure when saving into a non-existent directory
        let invalidURL = tempDir.appendingPathComponent("missing-dir/fail.png")
        XCTAssertThrowsError(try DeliveryService.savePNG(composite, backingScale: 2.0, to: invalidURL))
    }

    func testToolbarPositionerSmallAndEdgeSelectionsStayInBounds() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let containerSize = CGSize(width: 480, height: 90)

        // Tiny selection near bottom-right corner
        let bottomRightTiny = CGRect(x: 1410, y: 870, width: 20, height: 20)
        let brPlacement = ToolbarPositioner.computeLayout(
            selectionRect: bottomRightTiny,
            screenBounds: screen,
            containerSize: containerSize
        )
        XCTAssertTrue(brPlacement.placedAbove)
        XCTAssertGreaterThanOrEqual(brPlacement.origin.x, 10)
        XCTAssertLessThanOrEqual(brPlacement.origin.x + containerSize.width, screen.width - 10)
        XCTAssertGreaterThanOrEqual(brPlacement.origin.y, 10)
        XCTAssertLessThanOrEqual(brPlacement.origin.y + containerSize.height, bottomRightTiny.minY)

        // Tiny selection near top-left corner
        let topLeftTiny = CGRect(x: 6, y: 6, width: 24, height: 24)
        let tlPlacement = ToolbarPositioner.computeLayout(
            selectionRect: topLeftTiny,
            screenBounds: screen,
            containerSize: containerSize
        )
        XCTAssertFalse(tlPlacement.placedAbove)
        XCTAssertGreaterThanOrEqual(tlPlacement.origin.x, 10)
        XCTAssertGreaterThanOrEqual(tlPlacement.origin.y, topLeftTiny.maxY)

        // Full-screen selection stays safely on-screen
        let fullPlacement = ToolbarPositioner.computeLayout(
            selectionRect: screen,
            screenBounds: screen,
            containerSize: containerSize
        )
        XCTAssertGreaterThanOrEqual(fullPlacement.origin.y, 10)
        XCTAssertLessThanOrEqual(fullPlacement.origin.y + containerSize.height, screen.height - 10)
    }

    // MARK: - Helpers

    private func makeCheckerboardImage(width: Int, height: Int) -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        )!
        let cell = 16
        for y in stride(from: 0, to: height, by: cell) {
            for x in stride(from: 0, to: width, by: cell) {
                let dark = ((x / cell) + (y / cell)) % 2 == 0
                context.setFillColor(dark ? NSColor(white: 0.12, alpha: 1).cgColor : NSColor(white: 0.94, alpha: 1).cgColor)
                context.fill(CGRect(x: x, y: y, width: cell, height: cell))
            }
        }
        return context.makeImage()!
    }

    private func samplePixelRGB(_ image: CGImage, x: Int, y: Int) -> [UInt8] {
        var pixel = [UInt8](repeating: 0, count: 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        return Array(pixel[0..<3])
    }
}
