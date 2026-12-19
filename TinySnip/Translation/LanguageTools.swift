import Foundation
import NaturalLanguage

enum LanguageTools {
    /// Curated fallback list used when `Translation.LanguageAvailability` is unavailable (macOS 14)
    /// or while system languages are still loading.
    static let fallbackSupportedLanguages: [String] = [
        "zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de", "es", "ru", "it", "pt"
    ]

    /// The first preferred macOS language, normalized to translation language identifiers
    /// ("zh-Hans", "zh-Hant", "en", "ja", ...).
    static func recommendedTarget(preferred: [String] = AppLanguage.systemPreferredLanguages) -> String {
        guard let first = preferred.first else { return "en" }
        return normalized(first)
    }

    static func normalized(_ identifier: String) -> String {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "en" }
        let language = Locale.Language(identifier: trimmed)
        guard let code = language.languageCode?.identifier else { return trimmed }
        if code == "zh" {
            let script = Locale.Language(identifier: language.maximalIdentifier).script?.identifier ?? "Hans"
            return "zh-\(script)"
        }
        return code
    }

    /// Same language and script, ignoring region ("en-GB" and "en" match; "zh-Hans" and "zh-Hant" do not).
    static func sameLanguage(_ a: String, _ b: String) -> Bool {
        let la = Locale.Language(identifier: a)
        let lb = Locale.Language(identifier: b)
        guard la.languageCode == lb.languageCode else { return false }
        let sa = Locale.Language(identifier: la.maximalIdentifier).script
        let sb = Locale.Language(identifier: lb.maximalIdentifier).script
        return sa == sb
    }

    static func displayName(_ identifier: String) -> String {
        Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }

    /// English name + code for AI prompts (e.g., "Chinese, Simplified (zh-Hans)").
    static func englishDescription(_ code: String) -> String {
        guard let name = Locale(identifier: "en").localizedString(forIdentifier: code), name != code else {
            return code
        }
        return "\(name) (\(code))"
    }

    /// Relaxed language detection for user-initiated OCR translation.
    /// Does not reject code, punctuation-heavy text, or short phrases.
    static func detectLanguage(of text: String, preferred: [String] = AppLanguage.systemPreferredLanguages) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "en" }

        let sample = String(trimmed.prefix(1500))
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)

        if let (language, probability) = recognizer.languageHypotheses(withMaximum: 1).first,
           language != .undetermined,
           probability >= 0.25 {
            return normalized(language.rawValue)
        }

        // Script heuristic fallback for short fragments or symbol-heavy snippets.
        var cjkCount = 0
        var kanaCount = 0
        var hangulCount = 0
        var latinCount = 0

        for scalar in sample.unicodeScalars {
            let v = scalar.value
            if (0x3040...0x30FF).contains(v) || (0x31F0...0x31FF).contains(v) {
                kanaCount += 1
            } else if (0xAC00...0xD7AF).contains(v) || (0x1100...0x11FF).contains(v) || (0x3130...0x318F).contains(v) {
                hangulCount += 1
            } else if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                cjkCount += 1
            } else if (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v) || (0x00C0...0x024F).contains(v) {
                latinCount += 1
            }
        }

        if kanaCount > 0 { return "ja" }
        if hangulCount > 0 { return "ko" }
        if cjkCount > 0 && cjkCount >= latinCount / 2 {
            let pref = recommendedTarget(preferred: preferred)
            return pref == "zh-Hant" ? "zh-Hant" : "zh-Hans"
        }
        return "en"
    }

    /// Chooses a sensible default target language given the detected source language.
    static func defaultTarget(forSource source: String, preferred: [String] = AppLanguage.systemPreferredLanguages) -> String {
        let pref = recommendedTarget(preferred: preferred)
        if sameLanguage(source, pref) {
            return sameLanguage(pref, "en") ? "zh-Hans" : "en"
        }
        return pref
    }

    /// Merges visual soft line wraps within paragraphs while keeping blank lines,
    /// bullet/numbered list items, and lines ending in terminal punctuation separate.
    static func mergeWrappedLines(_ text: String) -> String {
        let normalizedNewlines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalizedNewlines.components(separatedBy: "\n")
        guard rawLines.count > 1 else { return normalizedNewlines }

        var paragraphs: [String] = []
        var currentLine = ""

        for raw in rawLines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                if !currentLine.isEmpty {
                    paragraphs.append(currentLine)
                    currentLine = ""
                }
                if paragraphs.last != "" {
                    paragraphs.append("")
                }
                continue
            }

            if currentLine.isEmpty {
                currentLine = trimmed
                continue
            }

            if endsWithTerminalPunctuation(currentLine) || isListItemStart(trimmed) {
                paragraphs.append(currentLine)
                currentLine = trimmed
            } else {
                currentLine = joinWrappedSegment(currentLine, trimmed)
            }
        }

        if !currentLine.isEmpty {
            paragraphs.append(currentLine)
        }
        while paragraphs.last == "" {
            paragraphs.removeLast()
        }
        return paragraphs.joined(separator: "\n")
    }

    private static func endsWithTerminalPunctuation(_ line: String) -> Bool {
        guard let last = line.unicodeScalars.last else { return false }
        return ".!?:;。！？：；…".unicodeScalars.contains(last)
    }

    private static func isListItemStart(_ line: String) -> Bool {
        let bulletPrefixes = ["- ", "* ", "• ", "· ", "▪ ", "▸ ", "– ", "— "]
        if bulletPrefixes.contains(where: { line.hasPrefix($0) }) {
            return true
        }
        // Numbered list item like "1. Foo" or "12) Bar".
        let digits = line.prefix(while: \.isNumber)
        if !digits.isEmpty, digits.count <= 3 {
            let rest = line.dropFirst(digits.count)
            if rest.hasPrefix(". ") || rest.hasPrefix(") ") || rest.hasPrefix("、") {
                return true
            }
        }
        return false
    }

    private static func joinWrappedSegment(_ lhs: String, _ rhs: String) -> String {
        if lhs.hasSuffix("-") && lhs.dropLast().unicodeScalars.last.map(isASCIIAlpha) == true
            && rhs.unicodeScalars.first.map(isASCIIAlpha) == true {
            return String(lhs.dropLast()) + rhs
        }
        if let last = lhs.unicodeScalars.last, let first = rhs.unicodeScalars.first,
           isCJK(last) && isCJK(first) {
            return lhs + rhs
        }
        return lhs + " " + rhs
    }

    private static func isASCIIAlpha(_ scalar: UnicodeScalar) -> Bool {
        (0x0041...0x005A).contains(scalar.value) || (0x0061...0x007A).contains(scalar.value)
    }

    private static func isCJK(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)
            || (0x3400...0x4DBF).contains(v)
            || (0x3040...0x30FF).contains(v)
            || (0x3000...0x303F).contains(v)
            || (0xFF00...0xFFEF).contains(v)
    }
}
