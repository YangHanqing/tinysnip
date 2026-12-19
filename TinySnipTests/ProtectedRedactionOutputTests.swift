import AppKit
import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import TinySnip

@MainActor
final class ProtectedRedactionOutputTests: XCTestCase {
    private let displaySize = CGSize(width: 40, height: 31)
    private let selection = CGRect(x: 3.3, y: 8.05, width: 33.2, height: 20.25)
    private let protected = CGRect(x: 12.2, y: 7.35, width: 15.4, height: 11.15)
    private let overlappingGlass = CGRect(x: 8.15, y: 9.4, width: 14.8, height: 12.7)
    private let nearbyGlass = CGRect(x: 28.2, y: 9.6, width: 6.2, height: 11.45)

    func testBothStylesIgnoreProtectedPixelsAtNativeAndMixedScales() throws {
        for fixture in [
            NativeSize(width: 40, height: 31, backingScale: 1),
            NativeSize(width: 80, height: 62, backingScale: 2),
            NativeSize(width: 64, height: 62, backingScale: 2)
        ] {
            let protectedPixels = nativeCoverage(in: fixture)
            let a = try makeInput(fixture, protectedPixels: protectedPixels, useBrightSecret: false)
            let b = try makeInput(fixture, protectedPixels: protectedPixels, useBrightSecret: true)
            let crop = DisplayGeometry.localRectToPixelRect(selection, displaySize: displaySize, imagePixelSize: fixture.size)
            let cropLocalProtected = protectedPixels.intersection(crop).offsetBy(dx: -crop.minX, dy: -crop.minY)
            let inputA = try Raster(a)
            let inputB = try Raster(b)
            XCTAssertNotEqual(inputA.rgba(x: Int(protectedPixels.midX), y: Int(protectedPixels.midY)),
                              inputB.rgba(x: Int(protectedPixels.midX), y: Int(protectedPixels.midY)))
            XCTAssertEqual(inputA.rgba(x: Int(crop.minX), y: Int(crop.minY)),
                           inputB.rgba(x: Int(crop.minX), y: Int(crop.minY)))

            for style in [RedactStyle.mosaic, .blur] {
                for level in RedactLevel.allCases {
                    let cover = Annotation(kind: .redact(style: style, level: level, rect: protected))
                    let annotations = [cover]
                    let outA = try composite(a, fixture: fixture, annotations: annotations)
                    let outB = try composite(b, fixture: fixture, annotations: annotations)
                    let label = "\(fixture.width)x\(fixture.height) \(level.rawValue) \(style.rawValue)"
                    XCTAssertEqual(outA.width, Int(crop.width), label)
                    XCTAssertEqual(outA.height, Int(crop.height), label)
                    let rasterA = try Raster(outA)
                    let rasterB = try Raster(outB)
                    XCTAssertEqual(rasterA.data, rasterB.data, label)
                    XCTAssertEqual(rasterA.rgba(x: 0, y: 0),
                                   inputA.rgba(x: Int(crop.minX), y: Int(crop.minY)), label)
                    assertOpaque(rasterA, at: cropLocalProtected, label: label)
                }
            }
        }
    }

    func testMixedOverlappingAndNearbyCoversIgnoreProtectedPixels() throws {
        let fixture = NativeSize(width: 80, height: 62, backingScale: 2)
        let protectedPixels = nativeCoverage(in: fixture)
        let grid = PrivacyRedactionGrid(displaySize: displaySize, imagePixelSize: fixture.size)
        let additional = try [overlappingGlass, nearbyGlass].map { try XCTUnwrap(grid.pixelsCovering($0)) }
        let a = try makeInput(fixture, protectedPixels: protectedPixels, useBrightSecret: false,
                              additionalProtected: additional)
        let b = try makeInput(fixture, protectedPixels: protectedPixels, useBrightSecret: true,
                              additionalProtected: additional)
        let crop = DisplayGeometry.localRectToPixelRect(selection, displaySize: displaySize, imagePixelSize: fixture.size)
        let cropLocalProtected = protectedPixels.intersection(crop).offsetBy(dx: -crop.minX, dy: -crop.minY)
        for mosaicLevel in RedactLevel.allCases {
            for glassLevel in RedactLevel.allCases {
                let mask = Annotation(kind: .redact(style: .mosaic, level: mosaicLevel, rect: protected))
                let overlap = Annotation(kind: .redact(style: .blur, level: glassLevel, rect: overlappingGlass))
                let nearby = Annotation(kind: .redact(style: .blur, level: glassLevel, rect: nearbyGlass))
                let annotations = [overlap, mask, nearby]
                let rasterA = try Raster(composite(a, fixture: fixture, annotations: annotations))
                let rasterB = try Raster(composite(b, fixture: fixture, annotations: annotations))
                let label = "mosaic=\(mosaicLevel.rawValue) frosted=\(glassLevel.rawValue)"
                XCTAssertEqual(rasterA.data, rasterB.data, label)
                assertOpaque(rasterA, at: cropLocalProtected, label: label)

                // The nearby effect must be active, not discarded to pass the comparison.
                let marker = CGPoint(x: (nearbyGlass.midX * 2).rounded() - crop.minX,
                                     y: (nearbyGlass.midY * 2).rounded() - crop.minY)
                let withoutNearby = try Raster(composite(a, fixture: fixture, annotations: [mask, overlap]))
                XCTAssertNotEqual(rasterA.rgba(x: Int(marker.x), y: Int(marker.y)),
                                  withoutNearby.rgba(x: Int(marker.x), y: Int(marker.y)), label)
            }
        }
    }

    func testBothCoverStylesFollowLightDarkAndTintedSurrounds() throws {
        let fixture = NativeSize(width: 80, height: 62, backingScale: 2)
        let pixels = nativeCoverage(in: fixture)
        let crop = DisplayGeometry.localRectToPixelRect(selection, displaySize: displaySize, imagePixelSize: fixture.size)
        let backgrounds: [(UInt8, UInt8, UInt8)] = [(255, 255, 255), (22, 26, 30), (184, 218, 244)]
        for background in backgrounds {
            let a = try makeInput(fixture, protectedPixels: pixels, useBrightSecret: false, background: background)
            let b = try makeInput(fixture, protectedPixels: pixels, useBrightSecret: true, background: background)
            let x = Int(pixels.midX - crop.minX), y = Int(pixels.midY - crop.minY)
            for style in [RedactStyle.mosaic, .blur] {
                for level in RedactLevel.allCases {
                    let annotations = [Annotation(kind: .redact(style: style, level: level, rect: protected))]
                    let cover = try Raster(composite(a, fixture: fixture, annotations: annotations))
                    XCTAssertEqual(cover, try Raster(composite(b, fixture: fixture, annotations: annotations)))
                    let rgba = cover.rgba(x: x, y: y)
                    XCTAssertEqual(rgba[3], 255)
                    for (value, expected) in zip(rgba.prefix(3), [background.0, background.1, background.2]) {
                        XCTAssertLessThan(abs(Int(value) - Int(expected)), 28, "\(style) \(level) on \(background)")
                    }
                }
            }
        }
    }

    func testWholeCropCoversCannotTakeColorFromOutsideExport() throws {
        let fixture = NativeSize(width: 80, height: 62, backingScale: 2)
        let crop = DisplayGeometry.localRectToPixelRect(selection, displaySize: displaySize, imagePixelSize: fixture.size)
        let a = try makeInput(fixture, protectedPixels: crop, useBrightSecret: false, background: (255, 255, 255))
        let b = try makeInput(fixture, protectedPixels: crop, useBrightSecret: true, background: (12, 16, 20))
        for style in [RedactStyle.mosaic, .blur] {
            for level in RedactLevel.allCases {
                let full = [Annotation(kind: .redact(style: style, level: level, rect: selection))]
                let first = try Raster(composite(a, fixture: fixture, annotations: full))
                XCTAssertEqual(first, try Raster(composite(b, fixture: fixture, annotations: full)))
                assertOpaque(first, at: CGRect(origin: .zero, size: crop.size), label: "No pixels available to sample")
            }
        }
    }

    func testFrostedGlassNeverPaintsOutsideOutwardNativeCoverage() throws {
        let fixture = NativeSize(width: 64, height: 62, backingScale: 2)
        let protectedPixels = nativeCoverage(in: fixture)
        let source = try makeInput(fixture, protectedPixels: protectedPixels, useBrightSecret: true)
        let crop = DisplayGeometry.localRectToPixelRect(selection, displaySize: displaySize, imagePixelSize: fixture.size)
        let cropLocalProtected = protectedPixels.intersection(crop).offsetBy(dx: -crop.minX, dy: -crop.minY)
        let unprotected = try Raster(composite(source, fixture: fixture, annotations: []))
        for level in RedactLevel.allCases {
            let annotation = Annotation(kind: .redact(style: .blur, level: level, rect: protected))
            let rendered = try Raster(composite(source, fixture: fixture, annotations: [annotation]))
            for y in 0..<rendered.height {
                for x in 0..<rendered.width {
                    guard !cropLocalProtected.contains(CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)) else { continue }
                    XCTAssertEqual(rendered.rgba(x: x, y: y), unprotected.rgba(x: x, y: y),
                                   "Frosted glass must not add a sampled halo at \(x),\(y)")
                }
            }
        }
    }

    func testProtectedTextureIsAlignedBetweenFullImageAndFractionalCrop() throws {
        let fixture = NativeSize(width: 64, height: 62, backingScale: 2)
        let input = try makeInput(fixture, protectedPixels: nativeCoverage(in: fixture), useBrightSecret: true,
                                  background: (246, 234, 215))
        let crop = DisplayGeometry.localRectToPixelRect(selection, displaySize: displaySize, imagePixelSize: fixture.size)
        let annotations = [
            Annotation(kind: .redact(style: .mosaic, level: .medium, rect: protected)),
            Annotation(kind: .redact(style: .blur, level: .light, rect: overlappingGlass))
        ]
        let whole = try XCTUnwrap(AnnotationRenderer.renderCompositeImage(
            baseImage: input, displaySize: displaySize, selectionRect: CGRect(origin: .zero, size: displaySize),
            annotations: annotations
        ))
        let reference = try Raster(XCTUnwrap(whole.cropping(to: crop)))
        let cropped = try Raster(composite(input, fixture: fixture, annotations: annotations))
        XCTAssertEqual(cropped, reference)
    }

    func testPreviewClipKeepsTilePhaseAtFractionalCropEdges() throws {
        let size = CGSize(width: 312, height: 135)
        let frame = CGRect(origin: .zero, size: size)
        let selection = CGRect(x: 20.22, y: 40.89, width: 260.72, height: 61.37)
        let mask = CGRect(x: 20.34, y: 41.27, width: 254.11, height: 57.66)
        for fixture in [
            NativeSize(width: 312, height: 135, backingScale: 1),
            NativeSize(width: 624, height: 270, backingScale: 2),
            NativeSize(width: 590, height: 251, backingScale: 2)
        ] {
            let source = try makeInput(fixture, protectedPixels: .zero, useBrightSecret: false)
            let crop = DisplayGeometry.localRectToPixelRect(selection, displaySize: size, imagePixelSize: fixture.size)
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            for style in [RedactStyle.mosaic, .blur] {
                for level in RedactLevel.allCases {
                    let annotations = [Annotation(kind: .redact(style: style, level: level, rect: mask))]
                    let preview = try XCTUnwrap(CGContext(
                        data: nil, width: fixture.width, height: fixture.height, bitsPerComponent: 8,
                        bytesPerRow: fixture.width * 4, space: space, bitmapInfo: Self.bitmapInfo.rawValue
                    ))
                    preview.translateBy(x: 0, y: fixture.size.height)
                    preview.scaleBy(x: fixture.size.width / size.width, y: -fixture.size.height / size.height)
                    preview.interpolationQuality = .high
                    AnnotationRenderer.drawCGImage(source, in: frame, flippedContext: preview)
                    AnnotationRenderer.clipToExportSelection(
                        selectionRect: selection, in: preview, displaySize: size, imagePixelSize: fixture.size
                    )
                    AnnotationRenderer.drawAnnotations(annotations, in: preview, displaySize: size,
                                                       baseImage: source, visiblePixels: crop)
                    let previewCrop = try XCTUnwrap(preview.makeImage()?.cropping(to: crop))
                    let exported = try XCTUnwrap(AnnotationRenderer.renderCompositeImage(
                        baseImage: source, displaySize: size, selectionRect: selection, annotations: annotations
                    ))
                    XCTAssertEqual(try Raster(previewCrop), try Raster(exported), "\(fixture.size) \(level)")
                }
            }
        }
    }

    func testProtectedOutputDoesNotDependOnLightOrDarkAppearance() throws {
        let fixture = NativeSize(width: 80, height: 62, backingScale: 2)
        let input = try makeInput(fixture, protectedPixels: nativeCoverage(in: fixture), useBrightSecret: true)
        let annotations = [
            Annotation(kind: .redact(style: .mosaic, level: .light, rect: protected)),
            Annotation(kind: .redact(style: .blur, level: .medium, rect: overlappingGlass)),
            Annotation(kind: .redact(style: .solidCover, rect: nearbyGlass))
        ]

        func render(with name: NSAppearance.Name) throws -> Raster {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            var result: Result<Raster, Error>?
            appearance.performAsCurrentDrawingAppearance {
                result = Result { try Raster(composite(input, fixture: fixture, annotations: annotations)) }
            }
            return try XCTUnwrap(result).get()
        }

        XCTAssertEqual(try render(with: .aqua), try render(with: .darkAqua))
    }

    func testPNGFileAndNamedPasteboardRepresentationsUseIdenticalProtectedPixels() throws {
        let fixture = NativeSize(width: 80, height: 62, backingScale: 2)
        let protectedPixels = nativeCoverage(in: fixture)
        let annotations = [
            Annotation(kind: .redact(style: .blur, level: .medium, rect: protected)),
            Annotation(kind: .redact(style: .mosaic, level: .heavy, rect: overlappingGlass))
        ]
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        var savedRasters: [Raster] = []
        for (index, useBrightSecret) in [false, true].enumerated() {
            let input = try makeInput(fixture, protectedPixels: protectedPixels, useBrightSecret: useBrightSecret)
            let composite = try composite(input, fixture: fixture, annotations: annotations)
            let expected = try Raster(composite)
            let url = directory.appendingPathComponent("synthetic-\(index).png")
            try DeliveryService.savePNG(composite, backingScale: fixture.backingScale, to: url)
            let fromFile = try decodeRaster(try Data(contentsOf: url))
            XCTAssertEqual(fromFile, expected)
            savedRasters.append(fromFile)

            try DeliveryService.copyImage(composite, backingScale: fixture.backingScale, to: board)
            for type in [NSPasteboard.PasteboardType.png, .tiff] {
                let encoded = try XCTUnwrap(board.data(forType: type))
                XCTAssertEqual(try decodeRaster(encoded), expected, type.rawValue)
            }
        }
        XCTAssertEqual(savedRasters[0], savedRasters[1])
    }

    private struct NativeSize {
        let width: Int
        let height: Int
        let backingScale: CGFloat
        var size: CGSize { CGSize(width: width, height: height) }
    }

    private func nativeCoverage(in fixture: NativeSize) -> CGRect {
        // A fractional region covers every native pixel it touches, not just pixels
        // whose center is inside. Compute the expected box independently of the renderer.
        let sx = CGFloat(fixture.width) / displaySize.width
        let sy = CGFloat(fixture.height) / displaySize.height
        let left = floor(protected.minX * sx), right = ceil(protected.maxX * sx)
        let top = floor(protected.minY * sy), bottom = ceil(protected.maxY * sy)
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    private func makeInput(
        _ fixture: NativeSize, protectedPixels: CGRect, useBrightSecret: Bool,
        background: (UInt8, UInt8, UInt8)? = nil, additionalProtected: [CGRect] = []
    ) throws -> CGImage {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(fixture.width * fixture.height * 4)
        for y in 0..<fixture.height {
            for x in 0..<fixture.width {
                let point = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5)
                if protectedPixels.contains(point) || additionalProtected.contains(where: { $0.contains(point) }) {
                    // Distinct colors and alpha so either residual image data or a
                    // translucent cover changes the final delivered raster.
                    bytes += useBrightSecret ? [252, 235, 8, 255] : [0, 8, 46, 128]
                } else if let background {
                    bytes += [background.0, background.1, background.2, 255]
                } else if (x / 3 + y / 7).isMultiple(of: 2) {
                    bytes += [20, 42, 67, 255]
                } else {
                    bytes += [224, 166, 117, 255]
                }
            }
        }
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        return try XCTUnwrap(CGImage(
            width: fixture.width, height: fixture.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: fixture.width * 4,
            space: space, bitmapInfo: Self.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
    }

    private func composite(
        _ input: CGImage, fixture: NativeSize, annotations: [Annotation]
    ) throws -> CGImage {
        try XCTUnwrap(AnnotationRenderer.renderCompositeImage(
            baseImage: input, displaySize: displaySize, selectionRect: selection,
            annotations: annotations
        ))
    }

    private func assertOpaque(_ raster: Raster, at rect: CGRect, label: String) {
        guard !rect.isEmpty, !rect.isNull else { return XCTFail(label) }
        for y in Int(rect.minY)..<Int(rect.maxY) {
            for x in Int(rect.minX)..<Int(rect.maxX) {
                XCTAssertEqual(raster.rgba(x: x, y: y).last, 255, "\(label) x=\(x),y=\(y)")
            }
        }
    }

    private nonisolated static let bitmapInfo = CGBitmapInfo(rawValue:
        CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
    )

    private func decodeRaster(_ encoded: Data) throws -> Raster {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(encoded as CFData, nil))
        return try Raster(XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil)))
    }

    private struct Raster: Equatable {
        let width: Int
        let height: Int
        let data: Data

        init(_ image: CGImage) throws {
            width = image.width
            height = image.height
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: space, bitmapInfo: ProtectedRedactionOutputTests.bitmapInfo.rawValue
            ))
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            data = Data(bytes: try XCTUnwrap(context.data), count: width * height * 4)
        }

        func rgba(x: Int, y: Int) -> [UInt8] {
            precondition((0..<width).contains(x) && (0..<height).contains(y))
            let offset = (y * width + x) * 4
            return Array(data[offset..<(offset + 4)])
        }
    }
}
