import AppKit

enum DeliveryError: LocalizedError {
    case imageEncodingFailed
    case pasteboardWriteFailed
    case fileWriteFailed(String)

    var errorDescription: String? {
        switch self {
        case .imageEncodingFailed:
            String(localized: "生成图片数据失败。")
        case .pasteboardWriteFailed:
            String(localized: "写入系统剪贴板失败。")
        case .fileWriteFailed(let detail):
            String(localized: "保存 PNG 文件失败：\(detail)")
        }
    }
}

enum DeliveryService {
    @MainActor
    static func copyImage(_ cgImage: CGImage, backingScale: CGFloat, to pasteboard: NSPasteboard = .general) throws {
        guard let pngData = AnnotationRenderer.pngData(from: cgImage, backingScale: backingScale) else {
            throw DeliveryError.imageEncodingFailed
        }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = NSSize(
            width: CGFloat(cgImage.width) / max(1, backingScale),
            height: CGFloat(cgImage.height) / max(1, backingScale)
        )

        pasteboard.clearContents()
        var wrote = pasteboard.setData(pngData, forType: .png)
        if let tiffData = rep.tiffRepresentation {
            wrote = pasteboard.setData(tiffData, forType: .tiff) || wrote
        }
        guard wrote else {
            throw DeliveryError.pasteboardWriteFailed
        }
    }

    @MainActor
    static func copyText(_ text: String, to pasteboard: NSPasteboard = .general) throws {
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else {
            throw DeliveryError.pasteboardWriteFailed
        }
    }

    static func savePNG(_ cgImage: CGImage, backingScale: CGFloat, to url: URL) throws {
        guard let pngData = AnnotationRenderer.pngData(from: cgImage, backingScale: backingScale) else {
            throw DeliveryError.imageEncodingFailed
        }
        do {
            try pngData.write(to: url, options: .atomic)
        } catch {
            throw DeliveryError.fileWriteFailed(error.localizedDescription)
        }
    }

    static func suggestedPNGFilename(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "TinySnip-\(formatter.string(from: date)).png"
    }
}
