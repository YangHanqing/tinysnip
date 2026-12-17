import AppKit
import ImageIO
import SwiftUI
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
        let baseImage = makeCheckerboardImage(width: Int(pixelSize.width), height: Int(pixelSize.height), cellSize: 10)
        let cache = EffectImageCache(baseImage: baseImage, displayScale: 2.0)

        let selection = CGRect(x: 40, y: 30, width: 320, height: 220)
        let blurRect = CGRect(x: 60, y: 50, width: 100, height: 80)
        let mosaicRect = CGRect(x: 200, y: 50, width: 100, height: 80)
        let annotations = [
            Annotation(kind: .redact(style: .blur, level: .medium, rect: blurRect)),
            Annotation(kind: .redact(style: .mosaic, level: .medium, rect: mosaicRect)),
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

    func testRedactLevelsProduceDistinctBlurAndMosaicOutputs() throws {
        let displaySize = CGSize(width: 400, height: 300)
        // 32px cells so 8/16/32px Gaussian sigmas (2x of the 4/8/16pt radii) still
        // change the contrast at adjacent cell centers.
        let blurBase = makeCheckerboardImage(width: 800, height: 600, cellSize: 32)
        let blurCache = EffectImageCache(baseImage: blurBase, displayScale: 2.0)

        let blurLight = try XCTUnwrap(blurCache.blurredImage(level: .light))
        let blurMedium = try XCTUnwrap(blurCache.blurredImage(level: .medium))
        let blurHeavy = try XCTUnwrap(blurCache.blurredImage(level: .heavy))

        func blockContrast(_ image: CGImage) -> Int {
            let darkCenter = samplePixelRGB(image, x: 144, y: 327)[0]
            let lightCenter = samplePixelRGB(image, x: 176, y: 327)[0]
            return abs(Int(lightCenter) - Int(darkCenter))
        }
        let lightContrast = blockContrast(blurLight)
        let mediumContrast = blockContrast(blurMedium)
        let heavyContrast = blockContrast(blurHeavy)
        XCTAssertGreaterThan(lightContrast, mediumContrast)
        XCTAssertGreaterThan(mediumContrast, heavyContrast)

        let mosaicBase = makeCheckerboardImage(width: 800, height: 600, cellSize: 10)
        let mosaicCache = EffectImageCache(baseImage: mosaicBase, displayScale: 2.0)
        let mosaicFrame = CGRect(origin: .zero, size: displaySize)
        func mosaicOutput(_ level: RedactLevel) throws -> CGImage {
            try XCTUnwrap(AnnotationRenderer.renderCompositeImage(
                baseImage: mosaicBase, displaySize: displaySize, selectionRect: mosaicFrame,
                annotations: [Annotation(kind: .redact(style: .mosaic, level: level, rect: mosaicFrame))],
                effectCache: mosaicCache
            ))
        }
        let mosaicLight = try mosaicOutput(.light)
        let mosaicMedium = try mosaicOutput(.medium)
        let mosaicHeavy = try mosaicOutput(.heavy)

        let sampleCoords = stride(from: 300, to: 420, by: 6).map { ($0, 310) }
        let lightPixels = sampleCoords.map { samplePixelRGB(mosaicLight, x: $0.0, y: $0.1) }
        let mediumPixels = sampleCoords.map { samplePixelRGB(mosaicMedium, x: $0.0, y: $0.1) }
        let heavyPixels = sampleCoords.map { samplePixelRGB(mosaicHeavy, x: $0.0, y: $0.1) }
        XCTAssertNotEqual(lightPixels, mediumPixels)
        XCTAssertNotEqual(mediumPixels, heavyPixels)

        // Verify composite rendering respects per-annotation RedactLevel.
        let selection = CGRect(x: 0, y: 0, width: 400, height: 300)
        let lightRect = CGRect(x: 20, y: 20, width: 170, height: 150)
        let heavyRect = CGRect(x: 200, y: 20, width: 170, height: 150)
        let composite = try XCTUnwrap(AnnotationRenderer.renderCompositeImage(
            baseImage: blurBase,
            displaySize: displaySize,
            selectionRect: selection,
            annotations: [
                Annotation(kind: .redact(style: .blur, level: .light, rect: lightRect)),
                Annotation(kind: .redact(style: .blur, level: .heavy, rect: heavyRect))
            ],
            effectCache: blurCache
        ))
        let leftContrast = abs(
            Int(samplePixelRGB(composite, x: 144, y: 327)[0]) -
            Int(samplePixelRGB(composite, x: 176, y: 327)[0])
        )
        let rightContrast = abs(
            Int(samplePixelRGB(composite, x: 432, y: 327)[0]) -
            Int(samplePixelRGB(composite, x: 464, y: 327)[0])
        )
        XCTAssertGreaterThan(leftContrast, rightContrast)
    }

    func testRedactTextOnlyToggleKeepsToolbarSize() {
        let session = CaptureSessionState()
        session.phase = .editing
        session.activeTool = .redact
        let host = NSHostingView(rootView: redactToolbar(session: session))
        host.sizingOptions = [.intrinsicContentSize]
        host.layoutSubtreeIfNeeded()
        let unchecked = host.fittingSize
        XCTAssertGreaterThan(unchecked.width, 200)
        XCTAssertGreaterThan(unchecked.height, 30)

        session.redactTextOnly = true
        host.layoutSubtreeIfNeeded()
        let checked = host.fittingSize
        XCTAssertEqual(unchecked.width, checked.width, accuracy: 0.5)
        XCTAssertEqual(unchecked.height, checked.height, accuracy: 0.5)
    }

    private func redactToolbar(session: CaptureSessionState) -> OverlayToolbarView {
        OverlayToolbarView(
            session: session,
            part: .accessories(above: false),
            onCopyText: {},
            onSavePNG: {},
            onCancel: {},
            onCopyImage: {},
            onCancelOCR: {},
            onContentMutated: {},
            onRetryAction: { _ in },
            onLayoutChange: {}
        )
    }

    func testCanvasPrimaryToolbarStaysPutAcrossToolsAndBanners() throws {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let narrow = CGRect(x: 0, y: 0, width: 405, height: 260)
        for (bounds, selection) in [
            (screen, CGRect(x: 400, y: 300, width: 400, height: 300)),
            (screen, CGRect(x: 42, y: 480, width: 340, height: 350)),
            (screen, CGRect(x: 1380, y: 830, width: 48, height: 40)),
            (screen, screen),
            (narrow, CGRect(x: 80, y: 35, width: 260, height: 151))
        ] {
            let image = makeCheckerboardImage(width: 80, height: 60)
            let state = CaptureSessionState()
            state.enterEditing(with: selection)
            let canvas = OverlayCanvasView(
                frame: bounds,
                snapshot: DisplaySnapshot(displayID: 0, screenFrame: bounds, backingScaleFactor: 1, cgImage: image, windows: []),
                effectCache: EffectImageCache(baseImage: image, displayScale: 1),
                session: state,
                actions: OverlayCanvasActions(
                    onHoverEnteredDisplay: { _ in }, onSelectionLocked: { _ in },
                    onCopyImage: { _ in }, onSavePNG: { _ in }, onCopyOCRText: { _ in },
                    onRedactText: { _, _ in }, onCancelOCR: { _ in },
                    onSessionContentMutated: { _ in }, onInactiveDisplayClick: {}, onCancel: {}
                )
            )
            let hosts = canvas.subviews.compactMap { $0 as? NSHostingView<OverlayToolbarView> }
            let main = try XCTUnwrap(hosts.first { $0.rootView.part == .main })
            let accessories = try XCTUnwrap(hosts.first { $0 !== main })
            let fixed = main.frame
            XCTAssertTrue(bounds.insetBy(dx: 10, dy: 10).contains(fixed))
            XCTAssertTrue(accessories.isHidden)
            if selection.maxY == 830 {
                XCTAssertEqual(fixed.minY, 838, accuracy: 0.5)
            }
            for tool in AnnotationTool.allCases {
                state.activeTool = tool
                state.redactTextOnly = tool == .redact
                state.isRedactingText = tool == .redact
                canvas.refreshToolbarLayout()
                XCTAssertEqual(main.frame, fixed)
                XCTAssertFalse(accessories.isHidden)
                XCTAssertTrue(bounds.insetBy(dx: 10, dy: 10).contains(accessories.frame))
                XCTAssertFalse(fixed.intersects(accessories.frame))
                if selection.maxY == 830 {
                    XCTAssertLessThan(accessories.frame.maxY, fixed.minY)
                }
            }
            state.statusMessage = StatusBanner(
                message: String(repeating: "正在识别文字，您可以取消并回到截图选区。", count: 20),
                isError: false, isProgress: true, canCancelOCR: true
            )
            canvas.refreshToolbarLayout()
            XCTAssertEqual(main.frame, fixed)
            XCTAssertFalse(accessories.isHidden)
            XCTAssertTrue(bounds.insetBy(dx: 10, dy: 10).contains(accessories.frame))
            XCTAssertFalse(fixed.intersects(accessories.frame))

            state.activeTool = nil
            state.statusMessage = nil
            state.isRedactingText = false
            canvas.refreshToolbarLayout()
            XCTAssertEqual(main.frame, fixed)
            XCTAssertTrue(accessories.isHidden)

            // The OCR reminder is visible even after dismissing the tool; pending/review/failed
            // are durable privacy states, not one-shot notices. None may move the main bar.
            XCTAssertTrue(state.beginTextRedaction(in: selection))
            canvas.refreshToolbarLayout()
            XCTAssertTrue(state.imageDeliveryBlockedByRedaction)
            XCTAssertEqual(main.frame, fixed)
            XCTAssertFalse(accessories.isHidden)
            state.requestTextRedactionReview()
            canvas.refreshToolbarLayout()
            XCTAssertEqual(main.frame, fixed)
            XCTAssertFalse(accessories.isHidden)
            XCTAssertTrue(state.imageDeliveryBlockedByRedaction)
            XCTAssertTrue(state.visibleStatusBanner?.additionalActions.contains(.approveTextRedaction) == true)
            accessories.rootView.onRetryAction(.approveTextRedaction)
            XCTAssertFalse(state.imageDeliveryBlockedByRedaction)
            XCTAssertTrue(accessories.isHidden)
            XCTAssertEqual(main.frame, fixed)

            XCTAssertTrue(state.beginTextRedaction(in: selection))
            state.markTextRedactionUnresolved("未完成文字打码；可重试或整块遮盖。")
            canvas.refreshToolbarLayout()
            XCTAssertTrue(state.imageDeliveryBlockedByRedaction)
            XCTAssertEqual(main.frame, fixed)
            XCTAssertFalse(accessories.isHidden)
            XCTAssertFalse(fixed.intersects(accessories.frame))
            XCTAssertTrue(bounds.insetBy(dx: 10, dy: 10).contains(accessories.frame))
            accessories.rootView.onDiscardConfirmationChange(true)
            XCTAssertTrue(accessories.rootView.isConfirmingDiscard)
            XCTAssertTrue(state.imageDeliveryBlockedByRedaction)
            XCTAssertEqual(main.frame, fixed)
            accessories.rootView.onDiscardConfirmationChange(false)
            XCTAssertFalse(accessories.rootView.isConfirmingDiscard)
            accessories.rootView.onRetryAction(.discardTextRedaction)
            XCTAssertTrue(state.imageDeliveryBlockedByRedaction)

            accessories.rootView.onRetryAction(.coverTextRedactionRegion)
            XCTAssertFalse(state.imageDeliveryBlockedByRedaction)
            XCTAssertEqual(main.frame, fixed)
            XCTAssertTrue(accessories.isHidden)
            let covered = state.annotations
            XCTAssertTrue(state.beginTextRedaction(in: selection))
            state.markTextRedactionUnresolved("未完成文字打码；可重试或整块遮盖。")
            canvas.refreshToolbarLayout()
            accessories.rootView.onDiscardConfirmationChange(true)
            accessories.rootView.onRetryAction(.discardTextRedaction)
            XCTAssertFalse(state.imageDeliveryBlockedByRedaction)
            XCTAssertEqual(state.annotations, covered)
            XCTAssertEqual(main.frame, fixed)
            XCTAssertTrue(accessories.isHidden)
        }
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

    func testOverlayCanvasCursorResolution() {
        let selection = CGRect(x: 100, y: 100, width: 400, height: 300)
        let toolbar = CGRect(x: 100, y: 408, width: 400, height: 42)
        let activeText = CGRect(x: 150, y: 150, width: 120, height: 32)

        // Selecting phase always uses crosshair
        XCTAssertEqual(
            OverlayCanvasView.resolveCursor(
                phase: .selecting,
                activeTool: nil,
                selectionRect: .zero,
                toolbarFrame: nil,
                activeTextFrame: nil,
                point: CGPoint(x: 50, y: 50)
            ),
            .crosshair
        )

        // Shape (rectangle) & redact (mosaic) tools: crosshair inside selection, arrow on toolbar and outside selection
        for tool in [AnnotationTool.shape, .redact, .arrow, .brush] {
            XCTAssertEqual(
                OverlayCanvasView.resolveCursor(
                    phase: .editing,
                    activeTool: tool,
                    selectionRect: selection,
                    toolbarFrame: toolbar,
                    activeTextFrame: nil,
                    point: CGPoint(x: 250, y: 250)
                ),
                .crosshair
            )
            XCTAssertEqual(
                OverlayCanvasView.resolveCursor(
                    phase: .editing,
                    activeTool: tool,
                    selectionRect: selection,
                    toolbarFrame: toolbar,
                    activeTextFrame: nil,
                    point: CGPoint(x: 200, y: 425)
                ),
                .arrow
            )
            XCTAssertEqual(
                OverlayCanvasView.resolveCursor(
                    phase: .editing,
                    activeTool: tool,
                    selectionRect: selection,
                    toolbarFrame: toolbar,
                    activeTextFrame: nil,
                    point: CGPoint(x: 30, y: 30)
                ),
                .arrow
            )
        }

        // Toolbar overlapping a resize handle still stays arrow
        let overlappingToolbar = CGRect(x: 90, y: 390, width: 300, height: 42)
        XCTAssertEqual(
            OverlayCanvasView.resolveCursor(
                phase: .editing,
                activeTool: .shape,
                selectionRect: selection,
                toolbarFrame: overlappingToolbar,
                activeTextFrame: nil,
                point: CGPoint(x: 100, y: 400)
            ),
            .arrow
        )

        // Resize handle outside toolbar uses crosshair
        XCTAssertEqual(
            OverlayCanvasView.resolveCursor(
                phase: .editing,
                activeTool: nil,
                selectionRect: selection,
                toolbarFrame: toolbar,
                activeTextFrame: nil,
                point: CGPoint(x: 100, y: 100)
            ),
            .crosshair
        )

        // Text tool and active text view use I-beam inside selection, arrow outside / on toolbar
        XCTAssertEqual(
            OverlayCanvasView.resolveCursor(
                phase: .editing,
                activeTool: .text,
                selectionRect: selection,
                toolbarFrame: toolbar,
                activeTextFrame: nil,
                point: CGPoint(x: 250, y: 250)
            ),
            .iBeam
        )
        XCTAssertEqual(
            OverlayCanvasView.resolveCursor(
                phase: .editing,
                activeTool: nil,
                selectionRect: selection,
                toolbarFrame: toolbar,
                activeTextFrame: activeText,
                point: CGPoint(x: 180, y: 165)
            ),
            .iBeam
        )
        XCTAssertEqual(
            OverlayCanvasView.resolveCursor(
                phase: .editing,
                activeTool: .text,
                selectionRect: selection,
                toolbarFrame: toolbar,
                activeTextFrame: nil,
                point: CGPoint(x: 200, y: 425)
            ),
            .arrow
        )

        // Select/move mode (nil tool) uses openHand inside selection and arrow outside
        XCTAssertEqual(
            OverlayCanvasView.resolveCursor(
                phase: .editing,
                activeTool: nil,
                selectionRect: selection,
                toolbarFrame: toolbar,
                activeTextFrame: nil,
                point: CGPoint(x: 250, y: 250)
            ),
            .openHand
        )
        XCTAssertEqual(
            OverlayCanvasView.resolveCursor(
                phase: .editing,
                activeTool: nil,
                selectionRect: selection,
                toolbarFrame: toolbar,
                activeTextFrame: nil,
                point: CGPoint(x: 30, y: 30)
            ),
            .arrow
        )
    }

    // MARK: - Helpers

    private func makeCheckerboardImage(width: Int, height: Int, cellSize: Int = 16) -> CGImage {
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
        for y in stride(from: 0, to: height, by: cellSize) {
            for x in stride(from: 0, to: width, by: cellSize) {
                let dark = ((x / cellSize) + (y / cellSize)) % 2 == 0
                context.setFillColor(dark ? NSColor(white: 0.12, alpha: 1).cgColor : NSColor(white: 0.94, alpha: 1).cgColor)
                context.fill(CGRect(x: x, y: y, width: cellSize, height: cellSize))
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
