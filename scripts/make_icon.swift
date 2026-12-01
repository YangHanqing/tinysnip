// Reproducible macOS AppIcon artwork for TinySnip. No external fonts, images or drawing libraries.
// Usage: swift scripts/make_icon.swift TinySnip/Assets.xcassets/AppIcon.appiconset
import AppKit

let outDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func render(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    defer { NSGraphicsContext.restoreGraphicsState() }

    let scale = CGFloat(pixels) / 1024.0
    let transform = NSAffineTransform()
    transform.scale(by: scale)
    transform.concat()

    func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
        NSColor(calibratedRed: r, green: g, blue: b, alpha: a)
    }
    func rounded(_ rect: NSRect, _ radius: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    }
    func shadow(_ blur: CGFloat, _ offset: CGFloat, _ opacity: CGFloat) {
        let s = NSShadow()
        s.shadowColor = NSColor.black.withAlphaComponent(opacity)
        s.shadowBlurRadius = blur
        s.shadowOffset = NSSize(width: 0, height: offset)
        s.set()
    }
    func gradient(_ path: NSBezierPath, _ top: NSColor, _ bottom: NSColor, angle: CGFloat = 90) {
        NSGradient(starting: bottom, ending: top)!.draw(in: path, angle: angle)
    }

    // Base squircle tile (emerald-teal palette)
    let tile = rounded(NSRect(x: 100, y: 100, width: 824, height: 824), 185)
    NSGraphicsContext.saveGraphicsState()
    shadow(22, -10, 0.22)
    gradient(tile, color(0.16, 0.85, 0.62), color(0.03, 0.46, 0.39))
    NSGraphicsContext.restoreGraphicsState()

    // Diagonal top-left sheen clipped to tile
    NSGraphicsContext.saveGraphicsState()
    tile.addClip()
    let sheen = rounded(NSRect(x: 101, y: 101, width: 822, height: 822), 184)
    NSGradient(starting: color(1, 1, 1, 0.28), ending: color(1, 1, 1, 0))!.draw(in: sheen, angle: -55)
    NSGraphicsContext.restoreGraphicsState()

    color(1, 1, 1, 0.26).setStroke()
    tile.lineWidth = 1.5
    tile.stroke()

    // Subtle frosted window card in the background representing captured screen/window
    let card = rounded(NSRect(x: 210, y: 230, width: 604, height: 540), 54)
    NSGraphicsContext.saveGraphicsState()
    shadow(18, -10, 0.16)
    gradient(card, color(0.95, 1.0, 0.98, 0.34), color(0.80, 0.96, 0.90, 0.20))
    NSGraphicsContext.restoreGraphicsState()
    color(1, 1, 1, 0.32).setStroke()
    card.lineWidth = 2
    card.stroke()

    // Central luminous capture frame
    let cropRect = NSRect(x: 266, y: 286, width: 492, height: 428)
    let cropFill = rounded(cropRect, 30)
    NSGraphicsContext.saveGraphicsState()
    shadow(16, -8, 0.18)
    gradient(cropFill, color(1, 1, 1, 0.96), color(0.88, 0.97, 0.94, 0.93))
    NSGraphicsContext.restoreGraphicsState()

    // Subtle dashed selection guide inside crop rectangle
    let innerGuide = rounded(cropRect.insetBy(dx: 8, dy: 8), 24)
    color(0.06, 0.56, 0.44, 0.22).setStroke()
    innerGuide.lineWidth = 3
    innerGuide.stroke()

    // Four bold white viewfinder corner brackets around the capture frame
    let bracketOffset: CGFloat = 24
    let bx0 = cropRect.minX - bracketOffset
    let by0 = cropRect.minY - bracketOffset
    let bx1 = cropRect.maxX + bracketOffset
    let by1 = cropRect.maxY + bracketOffset
    let arm: CGFloat = 104
    let r: CGFloat = 34

    let brackets = NSBezierPath()
    brackets.lineWidth = 44
    brackets.lineCapStyle = .round
    brackets.lineJoinStyle = .round

    // Top-left
    brackets.move(to: NSPoint(x: bx0, y: by1 - arm))
    brackets.line(to: NSPoint(x: bx0, y: by1 - r))
    brackets.appendArc(withCenter: NSPoint(x: bx0 + r, y: by1 - r), radius: r, startAngle: 180, endAngle: 90, clockwise: true)
    brackets.line(to: NSPoint(x: bx0 + arm, y: by1))

    // Top-right
    brackets.move(to: NSPoint(x: bx1 - arm, y: by1))
    brackets.line(to: NSPoint(x: bx1 - r, y: by1))
    brackets.appendArc(withCenter: NSPoint(x: bx1 - r, y: by1 - r), radius: r, startAngle: 90, endAngle: 0, clockwise: true)
    brackets.line(to: NSPoint(x: bx1, y: by1 - arm))

    // Bottom-right
    brackets.move(to: NSPoint(x: bx1, y: by0 + arm))
    brackets.line(to: NSPoint(x: bx1, y: by0 + r))
    brackets.appendArc(withCenter: NSPoint(x: bx1 - r, y: by0 + r), radius: r, startAngle: 0, endAngle: -90, clockwise: true)
    brackets.line(to: NSPoint(x: bx1 - arm, y: by0))

    // Bottom-left
    brackets.move(to: NSPoint(x: bx0 + arm, y: by0))
    brackets.line(to: NSPoint(x: bx0 + r, y: by0))
    brackets.appendArc(withCenter: NSPoint(x: bx0 + r, y: by0 + r), radius: r, startAngle: -90, endAngle: 180, clockwise: true)
    brackets.line(to: NSPoint(x: bx0, y: by0 + arm))

    NSGraphicsContext.saveGraphicsState()
    shadow(14, -7, 0.22)
    color(1, 1, 1, 0.98).setStroke()
    brackets.stroke()
    NSGraphicsContext.restoreGraphicsState()

    // Subtle redacted/text hint bars in upper-left of captured canvas for context
    for (y, w) in [(612.0, 210.0), (554.0, 150.0)] {
        let bar = rounded(NSRect(x: 326, y: y, width: w, height: 26), 13)
        color(0.08, 0.56, 0.45, 0.22).setFill()
        bar.fill()
    }

    // Crisp annotation arrow inside the frame (warm coral-orange accent)
    let p0 = NSPoint(x: 368, y: 382)
    let p1 = NSPoint(x: 644, y: 584)
    let dx = p1.x - p0.x
    let dy = p1.y - p0.y
    let len = hypot(dx, dy)
    let ux = dx / len
    let uy = dy / len
    let px = -uy
    let py = ux

    let headLen: CGFloat = 104
    let headHalfW: CGFloat = 58
    let tailHalfW: CGFloat = 13
    let neckHalfW: CGFloat = 20
    let neckBase = NSPoint(x: p1.x - ux * (headLen * 0.72), y: p1.y - uy * (headLen * 0.72))

    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: p0.x + px * tailHalfW, y: p0.y + py * tailHalfW))
    arrow.line(to: NSPoint(x: neckBase.x + px * neckHalfW, y: neckBase.y + py * neckHalfW))
    arrow.line(to: NSPoint(x: p1.x - ux * headLen + px * headHalfW, y: p1.y - uy * headLen + py * headHalfW))
    arrow.line(to: p1)
    arrow.line(to: NSPoint(x: p1.x - ux * headLen - px * headHalfW, y: p1.y - uy * headLen - py * headHalfW))
    arrow.line(to: NSPoint(x: neckBase.x - px * neckHalfW, y: neckBase.y - py * neckHalfW))
    arrow.line(to: NSPoint(x: p0.x - px * tailHalfW, y: p0.y - py * tailHalfW))
    arrow.curve(to: NSPoint(x: p0.x + px * tailHalfW, y: p0.y + py * tailHalfW),
                controlPoint1: NSPoint(x: p0.x - ux * 16 - px * tailHalfW, y: p0.y - uy * 16 - py * tailHalfW),
                controlPoint2: NSPoint(x: p0.x - ux * 16 + px * tailHalfW, y: p0.y - uy * 16 + py * tailHalfW))
    arrow.close()

    NSGraphicsContext.saveGraphicsState()
    shadow(14, -7, 0.24)
    gradient(arrow, color(1.0, 0.56, 0.16), color(0.92, 0.28, 0.12), angle: 45)
    NSGraphicsContext.restoreGraphicsState()

    color(1, 1, 1, 0.5).setStroke()
    arrow.lineWidth = 2
    arrow.stroke()

    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try render(size * scale).write(to: outDir.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: outDir.appendingPathComponent("Contents.json"))
print("Wrote \(images.count) AppIcon images.")
