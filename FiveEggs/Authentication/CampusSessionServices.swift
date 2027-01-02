import Foundation
import Observation
import OSLog
import WUSTFoundation

nonisolated struct LibraryPageQuery: Hashable, Encodable, Sendable {
    let page: Int
    var booklistID: String? = nil
}

/// One instance per account and read operation. Never retain a completed response.
@MainActor
final class SharedCampusRead<Key: Hashable, Value: Sendable> {
    private struct Request: Hashable {
        let query: Key
        let generation: UInt64
    }
    private struct Read {
        let waiters: VerificationQueue<Value>
        let task: Task<Void, Never>
    }
    private var running: [Request: Read] = [:]
    private(set) var started = 0
    private(set) var joined = 0
    private(set) var peak = 0

    private func recordCounts() {
        AppDebug.log("read.\(Value.self) started=\(started) joined=\(joined) peak=\(peak)")
    }
    private var closed = false

    func load(_ query: Key, generation: UInt64, fetch: @escaping @MainActor () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        let key = Request(query: query, generation: generation)
        let read: Read
        let priority: TaskPriority = CampusSession.isManualRefresh ? .userInitiated : Task.currentPriority
        if let current = running[key] {
            // Waiters use continuations, so they do not automatically donate
            // their priority as awaiting Task.value would.
            if #available(iOS 26, macOS 26, watchOS 26, visionOS 26, *) {
                current.task.escalatePriority(to: priority)
            }
            joined += 1
            recordCounts()
            AppDebug.performance.emitEvent("SharedReadJoined")
            read = current
        } else {
            let waiters = VerificationQueue<Value>()
            let task = Task(priority: priority) { [weak self] in
                let interval = AppDebug.performance.beginInterval("SharedRead", id: AppDebug.performance.makeSignpostID())
                defer { AppDebug.performance.endInterval("SharedRead", interval) }
                let result: Result<Value, Error>
                do {
                    try Task.checkCancellation()
                    result = .success(try await fetch())
                } catch {
                    result = .failure(error)
                }
                // A cancelled fetch may finish after another read has taken its place.
                guard let self, self.running[key]?.waiters === waiters else { return }
                self.running[key] = nil
                waiters.finish(result)
            }
            read = Read(waiters: waiters, task: task)
            running[key] = read
            started += 1
            peak = max(peak, running.count)
            recordCounts()
        }
        defer {
            if read.waiters.count == 0, running[key]?.waiters === read.waiters {
                running[key] = nil
                read.task.cancel()
            }
        }
        let value = try await read.waiters.wait { !closed }
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        return value
    }

    func close() {
        closed = true
        for read in running.values {
            read.task.cancel()
            read.waiters.cancelAll()
        }
        running.removeAll()
    }
}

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
    @ObservationIgnored private var recentLoadTime: TimeInterval = 0
    @ObservationIgnored private var request: Task<CampusIdentityCode, Error>?
    private var closed = false

    init(now: @escaping () -> Date = { .now }) { self.now = now }

    var cached: CampusIdentityCode? {
        guard let code, code.expiresAt > now() else { return nil }
        return code
    }

    /// Budget for the whole request chain, including session recovery and image decoding.
    /// Keep a slow sample for several cycles without continually fetching on a short TTL.
    func prefetchDate(for current: CampusIdentityCode) -> Date {
        let lifetime = max(0, current.expiresAt.timeIntervalSince(current.fetchedAt))
        let lead = min(lifetime / 2, max(4, recentLoadTime + 1.25))
        return current.expiresAt.addingTimeInterval(-lead)
    }

    func load(refreshing previous: CampusIdentityCode?,
              fetch: @escaping () async throws -> CampusIdentityCode) async throws -> CampusIdentityCode {
        guard !closed else { throw CancellationError() }
        if let cached, cached.fetchedAt != previous?.fetchedAt { return cached }
        if let request { return try await request.value }
        let task = Task {
            defer { request = nil }
            let started = now()
            #if DEBUG
            let result = try await LoginDiagnostics.$requestID.withValue(String(UUID().uuidString.prefix(8))) {
                LoginDiagnostics.record("identity.fetch refreshing=\(previous != nil)")
                do {
                    let value = try await fetch()
                    LoginDiagnostics.record("identity.decoded remainingSeconds=\(Int(value.expiresAt.timeIntervalSince(now())))")
                    return value
                } catch {
                    LoginDiagnostics.record("identity.failed \(LoginDiagnostics.failure(error))")
                    throw error
                }
            }
            #else
            let result = try await fetch()
            #endif
            try Task.checkCancellation()
            guard !closed else { throw CancellationError() }
            let received = now()
            guard result.expiresAt > received else { throw WUSTOperation.identityCode.failure(for: WUSTFailureReason.inconsistent) }
            recentLoadTime = max(recentLoadTime * 0.8, received.timeIntervalSince(started))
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
