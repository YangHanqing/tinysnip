import SwiftUI
@preconcurrency import Translation

/// Apple on-device Translation engine (macOS 15+).
/// - On macOS 26+ when the language pair is already `.installed`, translates directly without UI host.
/// - Otherwise uses SwiftUI's `.translationTask` via `SystemTranslationHost` so macOS can run the
///   session and prompt to download a missing language pack when needed.
@available(macOS 15.0, *)
@MainActor
@Observable
final class SystemTranslationEngine {
    struct Job: Equatable {
        var id: UUID
        var text: String
        var source: String
        var target: String
    }

    enum Outcome: Equatable {
        case translated(String)
        case cancelled
        case failed(String)
    }

    var configuration: TranslationSession.Configuration?
    @ObservationIgnored private var jobs: [Job] = []
    @ObservationIgnored private var running = false
    @ObservationIgnored private var activeID: UUID?
    @ObservationIgnored var deliver: ((Job, Outcome) -> Void)?

    static let failureMessage = String(localized: "系统翻译暂不可用。可在“系统设置 ▸ 通用 ▸ 语言与地区 ▸ 翻译语言”中下载所需语言。")

    func enqueue(_ job: Job) {
        activeID = job.id
        jobs.removeAll { $0.id != job.id }

        Task { @MainActor in
            guard self.activeID == job.id else {
                self.deliver?(job, .cancelled)
                return
            }

            let source = Locale.Language(identifier: job.source)
            let target = Locale.Language(identifier: job.target)
            let status = await LanguageAvailability().status(from: source, to: target)

            guard self.activeID == job.id else {
                self.deliver?(job, .cancelled)
                return
            }

            switch status {
            case .installed:
                if #available(macOS 26.0, *) {
                    await self.translateDirectly(job)
                    return
                }
            case .supported:
                break
            default:
                self.deliver?(
                    job,
                    .failed(String(localized: "系统翻译不支持从\(LanguageTools.displayName(job.source))翻译为\(LanguageTools.displayName(job.target))。"))
                )
                return
            }

            let shouldStart = self.jobs.isEmpty && !self.running
            self.jobs.append(job)
            if shouldStart {
                self.start()
            }
        }
    }

    func cancelAll() {
        activeID = nil
        jobs.removeAll()
    }

    @available(macOS 26.0, *)
    private func translateDirectly(_ job: Job) async {
        let session = TranslationSession(
            installedSource: Locale.Language(identifier: job.source),
            target: Locale.Language(identifier: job.target)
        )
        do {
            let response = try await session.translate(job.text)
            guard activeID == job.id else {
                deliver?(job, .cancelled)
                return
            }
            deliver?(job, .translated(response.targetText))
        } catch is CancellationError {
            deliver?(job, .cancelled)
        } catch {
            guard activeID == job.id else {
                deliver?(job, .cancelled)
                return
            }
            deliver?(job, .failed(Self.failureMessage))
        }
    }

    private func start() {
        guard let next = jobs.first else { return }
        let source = Locale.Language(identifier: next.source)
        let target = Locale.Language(identifier: next.target)
        if configuration?.source == source, configuration?.target == target {
            configuration?.invalidate()
        } else {
            configuration = TranslationSession.Configuration(source: source, target: target)
        }
    }

    func run(_ session: TranslationSession) async {
        guard !running, let config = configuration else { return }
        running = true
        while let index = jobs.firstIndex(where: {
            Locale.Language(identifier: $0.source) == config.source
                && Locale.Language(identifier: $0.target) == config.target
        }) {
            let job = jobs[index]
            if activeID != job.id {
                jobs.removeAll { $0.id == job.id }
                deliver?(job, .cancelled)
                continue
            }
            do {
                let response = try await session.translate(job.text)
                if activeID == job.id {
                    deliver?(job, .translated(response.targetText))
                } else {
                    deliver?(job, .cancelled)
                }
            } catch is CancellationError {
                deliver?(job, .cancelled)
            } catch {
                if activeID == job.id {
                    deliver?(job, .failed(Self.failureMessage))
                } else {
                    deliver?(job, .cancelled)
                }
            }
            jobs.removeAll { $0.id == job.id }
        }
        running = false
        if !jobs.isEmpty {
            start()
        }
    }

    nonisolated static func supportedTargets() async -> [String] {
        let languages = await LanguageAvailability().supportedLanguages
        var ids: [String] = []
        for language in languages {
            let id = language.languageCode?.identifier == "zh"
                ? LanguageTools.normalized(language.maximalIdentifier)
                : language.minimalIdentifier
            if !ids.contains(id) {
                ids.append(id)
            }
        }
        if ids.isEmpty {
            return LanguageTools.fallbackSupportedLanguages
        }
        return ids.sorted {
            LanguageTools.displayName($0).localizedStandardCompare(LanguageTools.displayName($1)) == .orderedAscending
        }
    }
}

@available(macOS 15.0, *)
struct SystemTranslationHost: View {
    let engine: SystemTranslationEngine

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .translationTask(engine.configuration) { session in
                await engine.run(session)
            }
    }
}
