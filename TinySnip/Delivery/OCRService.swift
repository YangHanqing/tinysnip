import CoreGraphics
import CoreML
import Foundation
import Vision
import os

enum OCRError: Error, Equatable, Sendable {
    case timedOut
    case engineFailed
}

enum OCRResult: Equatable, Sendable {
    case text(String)
    case noTextFound
    case cancelled
    case failed(OCRError)
}

enum OCRLinesResult: Equatable, Sendable {
    case lines([OCRService.RecognizedLine])
    case noTextFound
    case cancelled
    case failed(OCRError)
}

enum OCRStage: Equatable, Sendable {
    case recognizing
    case retryingFallback
}

/// Outcome of one engine attempt before fallback policy is applied.
enum OCREngineAttempt: Equatable, Sendable {
    case text(String)
    case noTextFound
    case cancelled
    case timedOut
    case failed
}

enum OCRService {
    struct RecognizedLine: Equatable, Sendable {
        var text: String
        var boundingBox: CGRect
    }

    private struct DebugHooks: Sendable {
        var primary: (@Sendable () async -> OCREngineAttempt)?
        var fallback: (@Sendable () async -> OCREngineAttempt)?
        var primaryTimeoutNanoseconds: UInt64
        var fallbackTimeoutNanoseconds: UInt64
    }

    private enum InternalAttempt: Sendable {
        case lines([RecognizedLine])
        case noTextFound
        case cancelled
        case timedOut
        case failed

        init(debugAttempt: OCREngineAttempt) {
            switch debugAttempt {
            case .text(let text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    self = .noTextFound
                } else {
                    self = .lines([RecognizedLine(text: trimmed, boundingBox: CGRect(x: 0, y: 0, width: 1, height: 1))])
                }
            case .noTextFound:
                self = .noTextFound
            case .cancelled:
                self = .cancelled
            case .timedOut:
                self = .timedOut
            case .failed:
                self = .failed
            }
        }
    }

    /// Blocks `VNImageRequestHandler.perform` from keeping the caller waiting after the deadline.
    /// A stuck Vision task does not finish when its `Task` is cancelled, so the continuation is
    /// resumed immediately and `VNRequest.cancel()` is only a best-effort stop.
    private final class AttemptBox: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<InternalAttempt, Never>?
        private var pending: InternalAttempt?
        private var resumed = false
        private var request: VNRecognizeTextRequest?
        private var operationTask: Task<Void, Never>?
        private var timeoutTask: Task<Void, Never>?

        func setContinuation(_ continuation: CheckedContinuation<InternalAttempt, Never>) {
            let pending: InternalAttempt? = lock.withLock {
                if resumed {
                    return self.pending
                }
                self.continuation = continuation
                return nil
            }
            if let pending {
                continuation.resume(returning: pending)
            }
        }

        var hasResumed: Bool {
            lock.withLock { resumed }
        }

        func storeRequest(_ request: VNRecognizeTextRequest) -> Bool {
            lock.withLock {
                if resumed { return false }
                self.request = request
                return true
            }
        }

        func setOperationTask(_ task: Task<Void, Never>) {
            let shouldCancel = lock.withLock { () -> Bool in
                operationTask = task
                return resumed
            }
            if shouldCancel {
                task.cancel()
            }
        }

        func setTimeoutTask(_ task: Task<Void, Never>) {
            let shouldCancel = lock.withLock { () -> Bool in
                timeoutTask = task
                return resumed
            }
            if shouldCancel {
                task.cancel()
            }
        }

        func cancelWork() {
            let snapshot: (VNRecognizeTextRequest?, Task<Void, Never>?) = lock.withLock {
                (request, operationTask)
            }
            snapshot.0?.cancel()
            snapshot.1?.cancel()
        }

        func resume(_ result: InternalAttempt) {
            let action: (CheckedContinuation<InternalAttempt, Never>?, Task<Void, Never>?, Task<Void, Never>?) = lock.withLock {
                if resumed {
                    return (nil, nil, nil)
                }
                resumed = true
                pending = result
                let continuation = self.continuation
                self.continuation = nil
                return (continuation, operationTask, timeoutTask)
            }
            action.1?.cancel()
            action.2?.cancel()
            action.0?.resume(returning: result)
        }
    }

    private static let logger = Logger(subsystem: "cn.hqyang.TinySnip", category: "OCR")
    private static let primaryEngineEnabled = OSAllocatedUnfairLock(initialState: true)
    private static let languageCache = OSAllocatedUnfairLock(initialState: [String: [String]]())
    private static let debugHooks = OSAllocatedUnfairLock<DebugHooks?>(initialState: nil)
    private static let defaultTimeoutNanoseconds: UInt64 = 4_500_000_000

    nonisolated static func recognize(
        _ image: CGImage,
        onStageChange: (@Sendable (OCRStage) -> Void)? = nil
    ) async -> OCRResult {
        switch await recognizeLines(image, onStageChange: onStageChange) {
        case .lines(let lines):
            return assemble(lines)
        case .noTextFound:
            return .noTextFound
        case .cancelled:
            return .cancelled
        case .failed(let error):
            return .failed(error)
        }
    }

    nonisolated static func recognizeLines(
        _ image: CGImage,
        onStageChange: (@Sendable (OCRStage) -> Void)? = nil
    ) async -> OCRLinesResult {
        let work = Task.detached(priority: .userInitiated) {
            await recognizeLinesOffMain(image, onStageChange: onStageChange)
        }
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }

    nonisolated static func resetForTesting() {
        primaryEngineEnabled.withLock { $0 = true }
        debugHooks.withLock { $0 = nil }
    }

    nonisolated static func setDebugHooksForTesting(
        primary: (@Sendable () async -> OCREngineAttempt)?,
        fallback: (@Sendable () async -> OCREngineAttempt)?,
        primaryTimeoutNanoseconds: UInt64 = defaultTimeoutNanoseconds,
        fallbackTimeoutNanoseconds: UInt64 = defaultTimeoutNanoseconds
    ) {
        debugHooks.withLock {
            $0 = DebugHooks(
                primary: primary,
                fallback: fallback,
                primaryTimeoutNanoseconds: primaryTimeoutNanoseconds,
                fallbackTimeoutNanoseconds: fallbackTimeoutNanoseconds
            )
        }
    }

    /// Top-to-bottom, then left-to-right. `boundingBox` uses Vision's bottom-left origin.
    static func assemble(_ lines: [RecognizedLine]) -> OCRResult {
        let text = sortLines(lines)
            .map(\.text)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? .noTextFound : .text(text)
    }

    /// Converts Vision normalized bottom-left text bounding boxes into flipped display-point
    /// redaction rects, padded for glyph coverage, merged for adjacent same-line fragments,
    /// and filtered against existing redactions.
    struct TextRedactionPlan: Equatable {
        let rects: [CGRect]
        let coversRecognizedLines: Bool
    }

    static func textRedactionRects(
        from lines: [RecognizedLine],
        croppedDisplayRect: CGRect,
        selectionRect: CGRect,
        existingRedactions: [CGRect] = []
    ) -> [CGRect] {
        textRedactionPlan(from: lines, croppedDisplayRect: croppedDisplayRect,
                          selectionRect: selectionRect, existingRedactions: existingRedactions).rects
    }

    static func textRedactionPlan(
        from lines: [RecognizedLine],
        croppedDisplayRect: CGRect,
        selectionRect: CGRect,
        existingRedactions: [CGRect] = []
    ) -> TextRedactionPlan {
        guard croppedDisplayRect.width > 0, croppedDisplayRect.height > 0,
              selectionRect.width >= 4, selectionRect.height >= 4 else {
            return TextRedactionPlan(rects: [], coversRecognizedLines: false)
        }

        // Crop edges were rounded to whole native pixels; allow at most one point.
        let cropRoundingTolerance = selectionRect.insetBy(dx: -1, dy: -1)
        let candidates: [CGRect] = lines.compactMap { line in
            let box = line.boundingBox
            guard box.minX.isFinite, box.minY.isFinite, box.width.isFinite, box.height.isFinite else { return nil }
            let rawRect = CGRect(
                x: croppedDisplayRect.minX + box.minX * croppedDisplayRect.width,
                y: croppedDisplayRect.minY + (1.0 - box.maxY) * croppedDisplayRect.height,
                width: box.width * croppedDisplayRect.width,
                height: box.height * croppedDisplayRect.height
            )
            guard rawRect.width >= 2, rawRect.height >= 2, cropRoundingTolerance.contains(rawRect) else { return nil }
            let padX = max(2.0, rawRect.height * 0.14)
            let padY = max(1.5, rawRect.height * 0.10)
            let padded = rawRect.insetBy(dx: -padX, dy: -padY).intersection(selectionRect)
            guard !padded.isNull, padded.width >= 4, padded.height >= 4 else { return nil }
            return padded
        }

        let rows = groupRectRows(candidates)
        var merged: [CGRect] = []
        for row in rows {
            for rect in row {
                if let last = merged.last, shouldMergeSameLineRects(last, rect) {
                    merged[merged.count - 1] = last.union(rect)
                } else {
                    merged.append(rect)
                }
            }
        }

        let existingNormalized = existingRedactions
            .map(\.standardized)
            .filter { $0.width >= 1 && $0.height >= 1 }
        let uncovered = merged.filter { candidate in
            !existingNormalized.contains { $0.contains(candidate) }
        }
        return TextRedactionPlan(rects: uncovered, coversRecognizedLines: !lines.isEmpty && candidates.count == lines.count)
    }

    private static func groupRectRows(_ rects: [CGRect]) -> [[CGRect]] {
        let sortedTopDown = rects.sorted { $0.midY < $1.midY }
        var rows: [[CGRect]] = []
        for rect in sortedTopDown {
            if var lastRow = rows.last,
               let anchor = lastRow.first,
               abs(rect.midY - anchor.midY) < max(anchor.height, rect.height) * 0.55 {
                lastRow.append(rect)
                rows[rows.count - 1] = lastRow
            } else {
                rows.append([rect])
            }
        }
        return rows.map { $0.sorted { $0.minX < $1.minX } }
    }

    private static func shouldMergeSameLineRects(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        let overlapY = min(lhs.maxY, rhs.maxY) - max(lhs.minY, rhs.minY)
        let minH = min(lhs.height, rhs.height)
        let maxH = max(lhs.height, rhs.height)
        guard minH > 0, overlapY >= minH * 0.6, maxH <= minH * 1.6 else {
            return false
        }
        let gapX = max(lhs.minX, rhs.minX) - min(lhs.maxX, rhs.maxX)
        return gapX <= minH * 0.6
    }

    private nonisolated static func recognizeLinesOffMain(
        _ image: CGImage,
        onStageChange: (@Sendable (OCRStage) -> Void)?
    ) async -> OCRLinesResult {
        let hooks = debugHooks.withLock { $0 }
        let primaryTimeout = hooks?.primaryTimeoutNanoseconds ?? defaultTimeoutNanoseconds
        let fallbackTimeout = hooks?.fallbackTimeoutNanoseconds ?? defaultTimeoutNanoseconds

        onStageChange?(.recognizing)
        if Task.isCancelled {
            return .cancelled
        }

        var primaryFailure: InternalAttempt?
        if primaryEngineEnabled.withLock({ $0 }) {
            let primary = await runPrimary(image: image, timeout: primaryTimeout, debug: hooks?.primary)
            switch primary {
            case .lines(let lines):
                return lines.isEmpty ? .noTextFound : .lines(lines)
            case .noTextFound:
                return .noTextFound
            case .cancelled:
                return .cancelled
            case .timedOut, .failed:
                primaryFailure = primary
                primaryEngineEnabled.withLock { $0 = false }
                onStageChange?(.retryingFallback)
            }
        }

        if Task.isCancelled {
            return .cancelled
        }

        let fallback = await runFallback(image: image, timeout: fallbackTimeout, debug: hooks?.fallback)
        switch fallback {
        case .lines(let lines):
            return lines.isEmpty ? .noTextFound : .lines(lines)
        case .noTextFound:
            return .noTextFound
        case .cancelled:
            return .cancelled
        case .timedOut:
            return .failed(.timedOut)
        case .failed:
            if case .timedOut = primaryFailure {
                return .failed(.timedOut)
            }
            return .failed(.engineFailed)
        }
    }

    private nonisolated static func runPrimary(
        image: CGImage,
        timeout: UInt64,
        debug: (@Sendable () async -> OCREngineAttempt)?
    ) async -> InternalAttempt {
        if let debug {
            return await runLogged("debug-primary", timeout: timeout) {
                InternalAttempt(debugAttempt: await debug())
            }
        }
        if #available(macOS 15.0, *) {
            return await runModern(image: image, timeout: timeout)
        }
        return await runLegacy(image: image, forceNonANE: false, timeout: timeout, engine: "legacy-accurate")
    }

    private nonisolated static func runFallback(
        image: CGImage,
        timeout: UInt64,
        debug: (@Sendable () async -> OCREngineAttempt)?
    ) async -> InternalAttempt {
        if let debug {
            return await runLogged("debug-fallback", timeout: timeout) {
                InternalAttempt(debugAttempt: await debug())
            }
        }
        // Accurate Chinese recognition on CPU (then GPU). Avoids the default ANE path that stalls on macOS 27.
        return await runLegacy(image: image, forceNonANE: true, timeout: timeout, engine: "legacy-non-ane")
    }

    @available(macOS 15.0, *)
    private nonisolated static func runModern(image: CGImage, timeout: UInt64) async -> InternalAttempt {
        await runLogged("modern-accurate", timeout: timeout) {
            var request = RecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = false
            request.recognitionLanguages = cachedModernLanguages()
            do {
                let observations = try await request.perform(on: image)
                let lines = observations.compactMap { observation -> RecognizedLine? in
                    guard let raw = observation.topCandidates(1).first?.string else { return nil }
                    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return nil }
                    return RecognizedLine(text: text, boundingBox: observation.boundingBox.cgRect)
                }
                return lines.isEmpty ? .noTextFound : .lines(lines)
            } catch is CancellationError {
                return .cancelled
            } catch {
                return .failed
            }
        }
    }

    private nonisolated static func runLegacy(
        image: CGImage,
        forceNonANE: Bool,
        timeout: UInt64,
        engine: String
    ) async -> InternalAttempt {
        let box = AttemptBox()
        let started = CFAbsoluteTimeGetCurrent()
        let attempt = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<InternalAttempt, Never>) in
                box.setContinuation(continuation)
                if box.hasResumed { return }
                DispatchQueue.global(qos: .userInitiated).async {
                    let result = performLegacy(image: image, forceNonANE: forceNonANE, box: box)
                    box.resume(result)
                }
                let timeoutTask = Task {
                    try? await Task.sleep(nanoseconds: timeout)
                    if Task.isCancelled { return }
                    box.cancelWork()
                    box.resume(.timedOut)
                }
                box.setTimeoutTask(timeoutTask)
            }
        } onCancel: {
            box.cancelWork()
            box.resume(.cancelled)
        }
        log(engine: engine, started: started, attempt: attempt)
        return attempt
    }

    private nonisolated static func performLegacy(
        image: CGImage,
        forceNonANE: Bool,
        box: AttemptBox
    ) -> InternalAttempt {
        if box.hasResumed {
            return .cancelled
        }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = false
        request.recognitionLanguages = cachedLegacyLanguages()
        if forceNonANE {
            _ = assignNonANE(request)
        }
        guard box.storeRequest(request) else {
            return .cancelled
        }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return .failed
        }
        if box.hasResumed {
            return .cancelled
        }
        let lines = (request.results ?? []).compactMap { observation -> RecognizedLine? in
            guard let raw = observation.topCandidates(1).first?.string else { return nil }
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return RecognizedLine(text: text, boundingBox: observation.boundingBox)
        }
        return lines.isEmpty ? .noTextFound : .lines(lines)
    }

    private nonisolated static func runLogged(
        _ engine: String,
        timeout: UInt64,
        operation: @escaping @Sendable () async -> InternalAttempt
    ) async -> InternalAttempt {
        let started = CFAbsoluteTimeGetCurrent()
        let attempt = await runAsyncAttempt(timeoutNanoseconds: timeout, operation: operation)
        log(engine: engine, started: started, attempt: attempt)
        return attempt
    }

    private nonisolated static func runAsyncAttempt(
        timeoutNanoseconds: UInt64,
        operation: @escaping @Sendable () async -> InternalAttempt
    ) async -> InternalAttempt {
        let box = AttemptBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<InternalAttempt, Never>) in
                box.setContinuation(continuation)
                if box.hasResumed { return }
                let task = Task {
                    let result = await operation()
                    box.resume(result)
                }
                box.setOperationTask(task)
                let timeoutTask = Task {
                    try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                    if Task.isCancelled { return }
                    box.cancelWork()
                    box.resume(.timedOut)
                }
                box.setTimeoutTask(timeoutTask)
            }
        } onCancel: {
            box.cancelWork()
            box.resume(.cancelled)
        }
    }

    private nonisolated static func log(engine: String, started: CFAbsoluteTime, attempt: InternalAttempt) {
        let milliseconds = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
        let outcome: String
        switch attempt {
        case .lines:
            outcome = "text"
        case .noTextFound:
            outcome = "noText"
        case .cancelled:
            outcome = "cancelled"
        case .timedOut:
            outcome = "timedOut"
        case .failed:
            outcome = "failed"
        }
        logger.info("engine=\(engine, privacy: .public) ms=\(milliseconds, privacy: .public) outcome=\(outcome, privacy: .public)")
    }

    private nonisolated static func cachedLegacyLanguages() -> [String] {
        if let cached = languageCache.withLock({ $0["legacy"] }) {
            return cached
        }
        let probe = VNRecognizeTextRequest()
        probe.recognitionLevel = .accurate
        let supported = (try? probe.supportedRecognitionLanguages()) ?? []
        let picked = pickLegacyLanguages(from: supported)
        languageCache.withLock { $0["legacy"] = picked }
        return picked
    }

    @available(macOS 15.0, *)
    private nonisolated static func cachedModernLanguages() -> [Locale.Language] {
        if let cached = languageCache.withLock({ $0["modern"] }) {
            return cached.map { Locale.Language(identifier: $0) }
        }
        var probe = RecognizeTextRequest()
        probe.recognitionLevel = .accurate
        let picked = pickModernLanguages(probe.supportedRecognitionLanguages)
        languageCache.withLock { $0["modern"] = picked.map(\.minimalIdentifier) }
        return picked
    }

    private nonisolated static func pickLegacyLanguages(from supported: [String]) -> [String] {
        var result: [String] = []
        func append(candidates: [String]) {
            for candidate in candidates {
                if let match = supported.first(where: { $0.caseInsensitiveCompare(candidate) == .orderedSame }),
                   !result.contains(match) {
                    result.append(match)
                    return
                }
            }
        }
        append(candidates: ["zh-Hans", "zh"])
        append(candidates: ["en-US", "en"])
        append(candidates: ["zh-Hant", "zh-TW"])
        if let preferred = AppLanguage.systemPreferredLanguages.first {
            let prefix = preferred.split(separator: "-").first.map(String.init) ?? preferred
            let covered = result.contains { $0.lowercased().hasPrefix(prefix.lowercased()) }
            if !covered, let match = supported.first(where: { $0.lowercased().hasPrefix(prefix.lowercased()) }) {
                result.append(match)
            }
        }
        return result.isEmpty ? ["en-US"] : result
    }

    @available(macOS 15.0, *)
    private nonisolated static func pickModernLanguages(_ supported: [Locale.Language]) -> [Locale.Language] {
        func exact(_ identifier: String) -> Locale.Language? {
            supported.first { $0.minimalIdentifier.caseInsensitiveCompare(identifier) == .orderedSame }
        }
        var chosen: [Locale.Language] = []
        func append(_ identifier: String) {
            guard let language = exact(identifier) else { return }
            if !chosen.contains(where: { $0.minimalIdentifier.caseInsensitiveCompare(language.minimalIdentifier) == .orderedSame }) {
                chosen.append(language)
            }
        }
        if exact("zh-Hans") != nil {
            append("zh-Hans")
        } else {
            append("zh")
        }
        if exact("en-US") != nil {
            append("en-US")
        } else {
            append("en")
        }
        if exact("zh-Hant") != nil {
            append("zh-Hant")
        } else {
            append("zh-TW")
        }
        if let preferred = AppLanguage.systemPreferredLanguages.first {
            let prefix = (preferred.split(separator: "-").first.map(String.init) ?? preferred).lowercased()
            let covered = chosen.contains { $0.minimalIdentifier.lowercased().hasPrefix(prefix) }
            if !covered, let match = supported.first(where: { $0.minimalIdentifier.lowercased().hasPrefix(prefix) }) {
                chosen.append(match)
            }
        }
        return chosen.isEmpty ? [Locale.Language(identifier: "en")] : chosen
    }

    private nonisolated static func assignNonANE(_ request: VNRecognizeTextRequest) -> String {
        guard let supported = try? request.supportedComputeStageDevices else {
            return "default"
        }
        var label = "default"
        for (stage, devices) in supported {
            guard let device = nonANEDevice(from: devices) else { continue }
            request.setComputeDevice(device, for: stage)
            label = deviceLabel(device)
        }
        return label
    }

    private nonisolated static func nonANEDevice(from devices: [MLComputeDevice]) -> MLComputeDevice? {
        var gpu: MLComputeDevice?
        for device in devices {
            switch device {
            case .cpu:
                return device
            case .gpu:
                gpu = device
            case .neuralEngine:
                continue
            @unknown default:
                continue
            }
        }
        return gpu
    }

    private nonisolated static func deviceLabel(_ device: MLComputeDevice) -> String {
        switch device {
        case .cpu:
            return "cpu"
        case .gpu:
            return "gpu"
        case .neuralEngine:
            return "ane"
        @unknown default:
            return "other"
        }
    }

    private nonisolated static func sortLines(_ lines: [RecognizedLine]) -> [RecognizedLine] {
        let sortedTopDown = lines.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        var rows: [[RecognizedLine]] = []
        for line in sortedTopDown {
            if var lastRow = rows.last,
               let anchor = lastRow.first,
               abs(line.boundingBox.midY - anchor.boundingBox.midY) < max(anchor.boundingBox.height, line.boundingBox.height) * 0.55 {
                lastRow.append(line)
                rows[rows.count - 1] = lastRow
            } else {
                rows.append([line])
            }
        }
        return rows.flatMap { row in
            row.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
        }
    }
}
