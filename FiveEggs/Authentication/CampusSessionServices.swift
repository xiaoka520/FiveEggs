import Foundation
import Observation
import WUSTFoundation

@Observable
final class CampusProfileService {
    private(set) var nickname: String?
    private let save: (String?) throws -> Void
    private var closed = false

    init(cached: String?, save: @escaping (String?) throws -> Void) {
        nickname = cached
        self.save = save
    }

    func refresh(fetch: () async throws -> String?) async throws {
        guard !closed else { throw CancellationError() }
        let name = try await fetch()
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        nickname = name
        try save(name)
    }

    func close() { closed = true }
}

@Observable
final class IdentityCodeService {
    private let now: () -> Date
    private var code: CampusIdentityCode?
    @ObservationIgnored private var request: Task<CampusIdentityCode, Error>?
    private var closed = false

    init(now: @escaping () -> Date = { .now }) { self.now = now }

    var cached: CampusIdentityCode? {
        guard let code, code.expiresAt > now() else { return nil }
        return code
    }

    func load(refreshing previous: CampusIdentityCode?,
              fetch: @escaping () async throws -> CampusIdentityCode) async throws -> CampusIdentityCode {
        guard !closed else { throw CancellationError() }
        if let cached, cached.fetchedAt != previous?.fetchedAt { return cached }
        if let request { return try await request.value }
        let task = Task {
            defer { request = nil }
            let result = try await fetch()
            try Task.checkCancellation()
            guard !closed else { throw CancellationError() }
            guard result.expiresAt > now() else { throw PersonalCenterError.invalidResponse }
            code = result
            return result
        }
        request = task
        return try await task.value
    }

    func close() {
        closed = true
        request?.cancel()
        code = nil
    }
}

/// Each continuation leaves the queue before it is resumed, including cancellation.
@MainActor
final class VerificationQueue<Value: Sendable> {
    private var waiters: [UUID: CheckedContinuation<Value, Error>] = [:]
    var count: Int { waiters.count }

    func wait(whileActive: () -> Bool) async throws -> Value {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled, whileActive() else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiters[id] = continuation
            }
        } onCancel: {
            Task { @MainActor in
                self.waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
            }
        }
    }

    func finish(_ result: Result<Value, Error>) {
        let pending = waiters.values
        waiters.removeAll()
        for waiter in pending { waiter.resume(with: result) }
    }

    func cancelAll() { finish(.failure(CancellationError())) }
}
