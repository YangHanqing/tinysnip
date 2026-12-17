import AppKit
import SwiftUI

enum AnnotationColor: String, CaseIterable, Identifiable, Sendable {
    case red, orange, yellow, green, blue, white, black

    var id: String { rawValue }

    var title: String {
        switch self {
        case .red: String(localized: "红色")
        case .orange: String(localized: "橙色")
        case .yellow: String(localized: "黄色")
        case .green: String(localized: "绿色")
        case .blue: String(localized: "蓝色")
        case .white: String(localized: "白色")
        case .black: String(localized: "黑色")
        }
    }

    var nsColor: NSColor {
        switch self {
        case .red: NSColor(srgbRed: 0.96, green: 0.24, blue: 0.22, alpha: 1)
        case .orange: NSColor(srgbRed: 0.98, green: 0.54, blue: 0.12, alpha: 1)
        case .yellow: NSColor(srgbRed: 0.98, green: 0.80, blue: 0.14, alpha: 1)
        case .green: NSColor(srgbRed: 0.10, green: 0.72, blue: 0.48, alpha: 1)
        case .blue: NSColor(srgbRed: 0.16, green: 0.50, blue: 0.96, alpha: 1)
        case .white: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        case .black: NSColor(srgbRed: 0.10, green: 0.10, blue: 0.12, alpha: 1)
        }
    }

    var cgColor: CGColor { nsColor.cgColor }
    var swiftUIColor: Color { Color(nsColor: nsColor) }
}

enum ShapeKind: String, CaseIterable, Identifiable, Sendable {
    case rectangle, ellipse
    var id: String { rawValue }
    var title: String {
        switch self {
        case .rectangle: String(localized: "矩形")
        case .ellipse: String(localized: "椭圆")
        }
    }
    var systemImage: String {
        switch self {
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        }
    }
}

enum RedactStyle: String, CaseIterable, Identifiable, Sendable {
    case blur, mosaic, solidCover

    static let defaultPreference: Self = .mosaic

    /// Preserve the existing persisted IDs. The emergency solid cover is an
    /// internal action, not a selectable default.
    static func preference(savedRawValue: String?) -> Self {
        guard let value = savedRawValue.flatMap(Self.init(rawValue:)),
              value.canBePreference else { return defaultPreference }
        return value
    }

    var canBePreference: Bool { self != .solidCover }
    var id: String { rawValue }
    var title: String {
        switch self {
        case .blur: String(localized: "装饰性模糊")
        case .mosaic: String(localized: "隐私遮盖")
        case .solidCover: String(localized: "实色遮盖")
        }
    }
    var systemImage: String {
        switch self {
        case .blur: "aqi.medium"
        case .mosaic: "squareshape.split.3x3"
        case .solidCover: "square.fill"
        }
    }
}

enum RedactLevel: String, CaseIterable, Identifiable, Sendable {
    case light, medium, heavy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light: String(localized: "弱")
        case .medium: String(localized: "中")
        case .heavy: String(localized: "强")
        }
    }

    /// Gaussian blur radius in display points. Rendered sigma is this times the screen scale:
    /// 4 / 8 / 16 px at 1x, 8 / 16 / 32 px at 2x.
    var blurRadius: CGFloat {
        switch self {
        case .light: 4.0
        case .medium: 8.0
        case .heavy: 16.0
        }
    }

    /// Subtle frosted-glass veil opacity layered on top of Gaussian blur.
    var blurVeilAlpha: CGFloat {
        switch self {
        case .light: 0.03
        case .medium: 0.05
        case .heavy: 0.08
        }
    }

    /// Mosaic cell size in display points. Rendered blocks are 4 / 8 / 16 px at 1x
    /// and 8 / 16 / 32 px at 2x.
    var mosaicScale: CGFloat {
        switch self {
        case .light: 4.0
        case .medium: 8.0
        case .heavy: 16.0
        }
    }
}

enum AnnotationTool: String, CaseIterable, Identifiable, Sendable {
    case arrow, shape, brush, text, redact
    var id: String { rawValue }
    var title: String {
        switch self {
        case .arrow: String(localized: "箭头")
        case .shape: String(localized: "形状")
        case .brush: String(localized: "画笔")
        case .text: String(localized: "文字")
        case .redact: String(localized: "打码")
        }
    }
}

enum AnnotationKind: Equatable, Sendable {
    case arrow(start: CGPoint, end: CGPoint, color: AnnotationColor, lineWidth: CGFloat)
    case shape(kind: ShapeKind, rect: CGRect, color: AnnotationColor, lineWidth: CGFloat)
    case brush(points: [CGPoint], color: AnnotationColor, lineWidth: CGFloat)
    case text(origin: CGPoint, text: String, color: AnnotationColor, fontSize: CGFloat)
    case redact(style: RedactStyle, level: RedactLevel = .medium, rect: CGRect)
}

struct Annotation: Identifiable, Equatable, Sendable {
    let id: UUID
    var kind: AnnotationKind

    init(id: UUID = UUID(), kind: AnnotationKind) {
        self.id = id
        self.kind = kind
    }

    /// Computes a normalized rect between two drag points, optionally constrained to a square.
    static func constrainedRect(from start: CGPoint, to end: CGPoint, square: Bool) -> CGRect {
        var dx = end.x - start.x
        var dy = end.y - start.y
        if square {
            let side = max(abs(dx), abs(dy))
            dx = dx >= 0 ? side : -side
            dy = dy >= 0 ? side : -side
        }
        let target = CGPoint(x: start.x + dx, y: start.y + dy)
        return CGRect(
            x: min(start.x, target.x),
            y: min(start.y, target.y),
            width: abs(dx),
            height: abs(dy)
        )
    }

    func translated(by delta: CGPoint) -> Annotation {
        var copy = self
        switch kind {
        case let .arrow(start, end, color, lineWidth):
            copy.kind = .arrow(
                start: CGPoint(x: start.x + delta.x, y: start.y + delta.y),
                end: CGPoint(x: end.x + delta.x, y: end.y + delta.y),
                color: color,
                lineWidth: lineWidth
            )
        case let .shape(shapeKind, rect, color, lineWidth):
            copy.kind = .shape(kind: shapeKind, rect: rect.offsetBy(dx: delta.x, dy: delta.y), color: color, lineWidth: lineWidth)
        case let .brush(points, color, lineWidth):
            copy.kind = .brush(
                points: points.map { CGPoint(x: $0.x + delta.x, y: $0.y + delta.y) },
                color: color,
                lineWidth: lineWidth
            )
        case let .text(origin, text, color, fontSize):
            copy.kind = .text(
                origin: CGPoint(x: origin.x + delta.x, y: origin.y + delta.y),
                text: text,
                color: color,
                fontSize: fontSize
            )
        case let .redact(style, level, rect):
            copy.kind = .redact(style: style, level: level, rect: rect.offsetBy(dx: delta.x, dy: delta.y))
        }
        return copy
    }

    /// Approximate visual bounding rectangle in flipped display coordinates.
    func boundingRect() -> CGRect {
        switch kind {
        case let .arrow(start, end, _, lineWidth):
            let pad = max(12, lineWidth * 3)
            return CGRect(
                x: min(start.x, end.x),
                y: min(start.y, end.y),
                width: abs(end.x - start.x),
                height: abs(end.y - start.y)
            ).insetBy(dx: -pad, dy: -pad)
        case let .shape(_, rect, _, lineWidth):
            let pad = max(4, lineWidth)
            return rect.standardized.insetBy(dx: -pad, dy: -pad)
        case let .brush(points, _, lineWidth):
            guard let first = points.first else { return .zero }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in points {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            let pad = max(6, lineWidth)
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).insetBy(dx: -pad, dy: -pad)
        case let .text(origin, text, _, fontSize):
            let size = Self.measuredTextSize(text, fontSize: fontSize)
            return CGRect(origin: origin, size: size)
        case let .redact(_, _, rect):
            return rect.standardized
        }
    }

    /// Hit-tests a point in flipped display coordinates with comfortable tolerance for selection.
    func hitTest(point: CGPoint, tolerance: CGFloat = 8) -> Bool {
        switch kind {
        case let .arrow(start, end, _, lineWidth):
            return Self.distanceFromPoint(point, toSegmentStart: start, end: end) <= max(tolerance, lineWidth + 5)
        case let .shape(shapeKind, rect, _, lineWidth):
            let normalized = rect.standardized
            let hitPad = max(tolerance, lineWidth * 0.5 + 5)
            switch shapeKind {
            case .rectangle:
                let outer = normalized.insetBy(dx: -hitPad, dy: -hitPad)
                guard outer.contains(point) else { return false }
                let inner = normalized.insetBy(dx: hitPad, dy: hitPad)
                if inner.width > 0 && inner.height > 0 {
                    return !inner.contains(point)
                }
                return true
            case .ellipse:
                guard normalized.width > 0, normalized.height > 0 else {
                    return normalized.insetBy(dx: -hitPad, dy: -hitPad).contains(point)
                }
                let rx = normalized.width / 2
                let ry = normalized.height / 2
                let cx = normalized.midX
                let cy = normalized.midY
                let dx = point.x - cx
                let dy = point.y - cy
                let outerDist = hypot(dx / max(rx + hitPad, 1), dy / max(ry + hitPad, 1))
                guard outerDist <= 1 else { return false }
                if rx > hitPad, ry > hitPad {
                    let innerDist = hypot(dx / (rx - hitPad), dy / (ry - hitPad))
                    return innerDist >= 1
                }
                return true
            }
        case let .brush(points, _, lineWidth):
            guard !points.isEmpty else { return false }
            let threshold = max(tolerance, lineWidth * 0.5 + 5)
            if points.count == 1 {
                return hypot(point.x - points[0].x, point.y - points[0].y) <= threshold
            }
            for i in 0..<(points.count - 1) {
                if Self.distanceFromPoint(point, toSegmentStart: points[i], end: points[i + 1]) <= threshold {
                    return true
                }
            }
            return false
        case .text:
            return boundingRect().insetBy(dx: -6, dy: -4).contains(point)
        case let .redact(_, _, rect):
            return rect.standardized.insetBy(dx: -3, dy: -3).contains(point)
        }
    }

    static func measuredTextSize(_ text: String, fontSize: CGFloat) -> CGSize {
        let displayText = text.isEmpty ? " " : text
        let font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let rect = (displayText as NSString).boundingRect(
            with: NSSize(width: 1200, height: 1200),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        )
        return CGSize(width: max(32, ceil(rect.width) + 16), height: max(ceil(fontSize * 1.45) + 8, ceil(rect.height) + 10))
    }

    private static func distanceFromPoint(_ p: CGPoint, toSegmentStart a: CGPoint, end b: CGPoint) -> CGFloat {
        let abx = b.x - a.x
        let aby = b.y - a.y
        let lenSq = abx * abx + aby * aby
        if lenSq <= 0.0001 {
            return hypot(p.x - a.x, p.y - a.y)
        }
        let t = max(0, min(1, ((p.x - a.x) * abx + (p.y - a.y) * aby) / lenSq))
        let proj = CGPoint(x: a.x + t * abx, y: a.y + t * aby)
        return hypot(p.x - proj.x, p.y - proj.y)
    }
}
