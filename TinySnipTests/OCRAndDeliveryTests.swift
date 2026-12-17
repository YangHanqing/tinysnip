import AppKit
import os
import XCTest
@testable import TinySnip

@MainActor
final class OCRAndDeliveryTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        OCRService.resetForTesting()
    }

    override func tearDown() async throws {
        OCRService.resetForTesting()
        try await super.tearDown()
    }

    func testOCRMixedChineseAndEnglishPreservesLines() async throws {
        let image = renderTextImage(lines: [
            "TinySnip 截图工具",
            "Build 2026 本地文字识别",
            "Hello macOS Sonoma"
        ])
        let recognized = try await recognizedText(in: image)
        XCTAssertTrue(recognized.contains("TinySnip"))
        XCTAssertTrue(recognized.contains("截图工具"))
        XCTAssertTrue(recognized.contains("Hello"))
        XCTAssertTrue(recognized.contains("\n"), "Expected line separation to be preserved: \(recognized)")
        if let first = recognized.range(of: "TinySnip"), let later = recognized.range(of: "Hello") {
            XCTAssertLessThan(first.lowerBound, later.lowerBound)
        }
    }

    func testOCRSimplifiedChinese() async throws {
        let image = renderTextImage(lines: ["简体中文识别测试"])
        let recognized = try await recognizedText(in: image)
        XCTAssertTrue(recognized.contains("简体"))
        XCTAssertTrue(recognized.contains("识别"))
    }

    func testOCRTraditionalChinese() async throws {
        let image = renderTextImage(lines: ["繁體中文辨識測試"])
        let recognized = try await recognizedText(in: image)
        XCTAssertTrue(recognized.contains("繁體"))
        XCTAssertTrue(recognized.contains("辨識"))
    }

    func testOCREnglish() async throws {
        let image = renderTextImage(lines: ["Hello TinySnip"])
        let recognized = try await recognizedText(in: image)
        XCTAssertTrue(recognized.contains("Hello"))
        XCTAssertTrue(recognized.contains("TinySnip"))
    }

    func testOCRBlankImageReturnsNoTextAndPreservesPasteboard() async throws {
        let blank = renderBlankImage(width: 320, height: 180)
        let pasteboard = makePasteboard("原有剪贴板内容")

        let result = await OCRService.recognize(blank)
        XCTAssertEqual(result, .noTextFound)
        copyIfRecognized(result, to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "原有剪贴板内容")
    }

    func testReadingOrderSortsTopToBottomThenLeftToRight() {
        let lines = [
            OCRService.RecognizedLine(text: "bottom", boundingBox: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.1)),
            OCRService.RecognizedLine(text: "top-right", boundingBox: CGRect(x: 0.55, y: 0.75, width: 0.3, height: 0.12)),
            OCRService.RecognizedLine(text: "top-left", boundingBox: CGRect(x: 0.08, y: 0.78, width: 0.3, height: 0.12))
        ]
        XCTAssertEqual(OCRService.assemble(lines), .text("top-left\ntop-right\nbottom"))
    }

    func testCancelReturnsCancelledAndDoesNotUseFallbackOrPasteboard() async {
        let fallbackCount = OSAllocatedUnfairLock(initialState: 0)
        OCRService.setDebugHooksForTesting(
            primary: {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
                return .cancelled
            },
            fallback: {
                fallbackCount.withLock { $0 += 1 }
                return .text("不应该出现")
            },
            primaryTimeoutNanoseconds: 5_000_000_000,
            fallbackTimeoutNanoseconds: 5_000_000_000
        )
        let pasteboard = makePasteboard("原有剪贴板内容")
        let started = Date()
        let task = Task { await OCRService.recognize(renderBlankImage(width: 32, height: 32)) }
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result, .cancelled)
        XCTAssertEqual(fallbackCount.withLock { $0 }, 0)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        copyIfRecognized(result, to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "原有剪贴板内容")

        let ranPrimary = OSAllocatedUnfairLock(initialState: false)
        OCRService.setDebugHooksForTesting(
            primary: {
                ranPrimary.withLock { $0 = true }
                return .text("仍然可用")
            },
            fallback: { .text("备用") }
        )
        let afterCancel = await OCRService.recognize(renderBlankImage(width: 32, height: 32))
        XCTAssertEqual(afterCancel, .text("仍然可用"))
        XCTAssertTrue(ranPrimary.withLock { $0 })
    }

    func testPrimaryTimeoutUsesFallbackThenBreakerSkipsPrimary() async {
        let primaryCount = OSAllocatedUnfairLock(initialState: 0)
        OCRService.setDebugHooksForTesting(
            primary: {
                primaryCount.withLock { $0 += 1 }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                return Task.isCancelled ? .timedOut : .text("主引擎")
            },
            fallback: { .text("备用结果") },
            primaryTimeoutNanoseconds: 200_000_000,
            fallbackTimeoutNanoseconds: 1_000_000_000
        )
        let image = renderBlankImage(width: 32, height: 32)
        let first = await OCRService.recognize(image)
        XCTAssertEqual(first, .text("备用结果"))
        XCTAssertEqual(primaryCount.withLock { $0 }, 1)

        let second = await OCRService.recognize(image)
        XCTAssertEqual(second, .text("备用结果"))
        XCTAssertEqual(primaryCount.withLock { $0 }, 1)
    }

    func testNoTextDoesNotFallbackOrTouchPasteboard() async {
        let fallbackCount = OSAllocatedUnfairLock(initialState: 0)
        OCRService.setDebugHooksForTesting(
            primary: { .noTextFound },
            fallback: {
                fallbackCount.withLock { $0 += 1 }
                return .text("不该兜底")
            }
        )
        let pasteboard = makePasteboard("原有剪贴板内容")
        let result = await OCRService.recognize(renderBlankImage(width: 32, height: 32))
        XCTAssertEqual(result, .noTextFound)
        XCTAssertEqual(fallbackCount.withLock { $0 }, 0)
        copyIfRecognized(result, to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "原有剪贴板内容")
    }

    func testEngineFailureAndTimeoutDoNotTouchPasteboard() async {
        let pasteboard = makePasteboard("原有剪贴板内容")
        OCRService.setDebugHooksForTesting(
            primary: { .failed },
            fallback: { .failed }
        )
        let failed = await OCRService.recognize(renderBlankImage(width: 32, height: 32))
        XCTAssertEqual(failed, .failed(.engineFailed))
        copyIfRecognized(failed, to: pasteboard)

        OCRService.resetForTesting()
        OCRService.setDebugHooksForTesting(
            primary: { .timedOut },
            fallback: { .timedOut }
        )
        let timedOut = await OCRService.recognize(renderBlankImage(width: 32, height: 32))
        XCTAssertEqual(timedOut, .failed(.timedOut))
        copyIfRecognized(timedOut, to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "原有剪贴板内容")
    }

    func testDeliveryServiceCopyImageAndTextIsolatedPasteboard() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        let image = renderTextImage(lines: ["Paste Test"])

        try DeliveryService.copyImage(image, backingScale: 2.0, to: pasteboard)
        XCTAssertNotNil(pasteboard.data(forType: .png))

        try DeliveryService.copyText("识别结果", to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "识别结果")
        XCTAssertNotEqual(pasteboard.name, NSPasteboard.Name.general)
    }

    func testOCRRecognizeLinesAndTextRedactionRects() async throws {
        let image = renderTextImage(lines: [
            "Secret Token 1234",
            "Public Line Below"
        ])
        let linesResult = await OCRService.recognizeLines(image)
        guard case .lines(let lines) = linesResult else {
            return XCTFail("Expected recognized lines, got \(linesResult)")
        }
        XCTAssertGreaterThanOrEqual(lines.count, 2)

        let selection = CGRect(x: 100, y: 50, width: 460, height: 170)
        let rects = OCRService.textRedactionRects(
            from: lines,
            croppedDisplayRect: selection,
            selectionRect: selection
        )
        XCTAssertGreaterThanOrEqual(rects.count, 2)
        for rect in rects {
            XCTAssertTrue(selection.contains(rect), "Redaction rect \(rect) should stay inside selection \(selection)")
        }
        // Top line in Vision has larger y, which must map to smaller minY in flipped display coordinates.
        XCTAssertLessThan(rects[0].minY, rects[1].minY)

        // Existing redactions covering the detected areas should be skipped to avoid duplicates.
        let deduplicated = OCRService.textRedactionRects(
            from: lines,
            croppedDisplayRect: selection,
            selectionRect: selection,
            existingRedactions: rects
        )
        XCTAssertTrue(deduplicated.isEmpty)

        // Batch commit creates a single undo snapshot while allowing per-box inspection.
        let session = CaptureSessionState()
        session.enterEditing(with: selection)
        session.commitAnnotations(rects.map { Annotation(kind: .redact(style: .blur, level: .heavy, rect: $0)) })
        XCTAssertEqual(session.annotations.count, rects.count)
        XCTAssertTrue(session.undo())
        XCTAssertTrue(session.annotations.isEmpty)
    }

    func testTextRedactionRectsCoordinateMappingAndColumnSeparation() {
        let cropped = CGRect(x: 50, y: 40, width: 400, height: 200)
        // Vision bottom-left origin: top row y=0.75..0.85, two close fragments on left and one distant column on right.
        let lines = [
            OCRService.RecognizedLine(text: "Hello", boundingBox: CGRect(x: 0.05, y: 0.75, width: 0.12, height: 0.10)),
            OCRService.RecognizedLine(text: "World", boundingBox: CGRect(x: 0.18, y: 0.75, width: 0.12, height: 0.10)),
            OCRService.RecognizedLine(text: "Column2", boundingBox: CGRect(x: 0.65, y: 0.75, width: 0.20, height: 0.10))
        ]
        let rects = OCRService.textRedactionRects(
            from: lines,
            croppedDisplayRect: cropped,
            selectionRect: cropped
        )
        // "Hello" and "World" should merge into one box; "Column2" remains separate.
        XCTAssertEqual(rects.count, 2)
        // Flipped y: (1 - 0.85) * 200 + 40 = 70 (minus vertical pad).
        XCTAssertLessThan(rects[0].minY, 72)
        XCTAssertGreaterThan(rects[0].maxY, 88)
        XCTAssertLessThan(rects[0].maxX, rects[1].minX)
    }

    // MARK: - Helpers

    private func recognizedText(in image: CGImage) async throws -> String {
        let result = await OCRService.recognize(image)
        guard case .text(let recognized) = result else {
            XCTFail("Expected recognized text, got \(result)")
            return ""
        }
        XCTAssertFalse(recognized.isEmpty)
        return recognized
    }

    private func makePasteboard(_ contents: String) -> NSPasteboard {
        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.clearContents()
        pasteboard.setString(contents, forType: .string)
        return pasteboard
    }

    /// Mirrors the coordinator: only recognized text may replace the clipboard.
    private func copyIfRecognized(_ result: OCRResult, to pasteboard: NSPasteboard) {
        guard case .text(let text) = result else { return }
        try? DeliveryService.copyText(text, to: pasteboard)
    }

    private func renderBlankImage(width: Int, height: Int) -> CGImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage!
    }

    private func renderTextImage(lines: [String]) -> CGImage {
        let width = 920
        let height = 340
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 34, weight: .regular),
            .foregroundColor: NSColor.black
        ]
        for (index, line) in lines.enumerated() {
            let y = CGFloat(height - 90 - index * 84)
            (line as NSString).draw(at: NSPoint(x: 48, y: y), withAttributes: attrs)
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage!
    }
}
