import Foundation

/// Keeps the user's command state independent of whether a framework callback
/// respects Task cancellation. A retired request may finish but cannot present.
@MainActor
final class CaptureStartup<Output> {
    private struct Request {
        let id: UUID
        let complete: @MainActor (Result<Output, Error>) -> Void
    }

    private let timeout: Duration
    private let maxOutstanding: Int
    private var pending: Request?
    private var work: [UUID: Task<Void, Never>] = [:]
    private var watchdog: Task<Void, Never>?

    var isStarting: Bool { pending != nil }

    init(timeout: Duration = .seconds(8), maxOutstanding: Int = 2) {
        self.timeout = timeout
        self.maxOutstanding = max(1, maxOutstanding)
    }

    func start(
        _ operation: @escaping @MainActor () async throws -> Output,
        completion: @escaping @MainActor (Result<Output, Error>) -> Void
    ) throws {
        guard pending == nil, work.count < maxOutstanding else {
            throw ScreenCaptureError.previousRequestsStillFinishing
        }

        let id = UUID()
        pending = Request(id: id, complete: completion)
        work[id] = Task { @MainActor [weak self] in
            let result: Result<Output, Error>
            do {
                try Task.checkCancellation()
                result = .success(try await operation())
            } catch {
                result = .failure(error)
            }
            self?.operationFinished(id: id, result: result)
        }
        let timeout = self.timeout
        watchdog = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            self?.deadlineReached(id: id)
        }
    }

    func cancel() {
        guard let id = pending?.id else { return }
        _ = takeRequest(id: id)
        work[id]?.cancel()
    }

    private func operationFinished(id: UUID, result: Result<Output, Error>) {
        work.removeValue(forKey: id)
        takeRequest(id: id)?.complete(result)
    }

    private func deadlineReached(id: UUID) {
        guard let request = takeRequest(id: id) else { return }
        work[id]?.cancel()
        request.complete(.failure(ScreenCaptureError.timedOut))
    }

    private func takeRequest(id: UUID) -> Request? {
        guard let request = pending, request.id == id else { return nil }
        pending = nil
        watchdog?.cancel()
        watchdog = nil
        return request
    }
}
