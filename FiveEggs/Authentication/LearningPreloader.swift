import Foundation
import Observation
import WUSTFoundation

/// Network retries run once per foreground visit. Storage retries stay inside the original task.
@MainActor
final class LearningLoginRetry {
    private var active = false
    private var pathAllowed = false
    private var attempted = false
    private var pending: (@MainActor () -> Void)?
    private var timer: Task<Void, Never>?
    private let delay: Duration
    private let platform: String

    init(platform: String = "learning", delay: Duration = .seconds(5)) {
        self.platform = platform
        self.delay = delay
    }

    // Repeat only the local read. Never replay an SSO exchange or a write.
    func readWithRetry<Value>(pending: (Value) -> Bool = { _ in false },
                              _ read: () throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        do {
            let value = try read()
            if !pending(value) { return value }
            Self.log(platform, "waitingForSync")
        } catch {
            if error is CancellationError { throw error }
            Self.log(platform, "storageReadFailed", error: error)
        }
        try await Task.sleep(for: delay)
        try Task.checkCancellation()
        Self.log(platform, "storageReadRetry")
        do { return try read() }
        catch {
            Self.log(platform, "storageReadFailed", error: error)
            throw error
        }
    }

    static func transient(_ error: Error) -> Bool {
        if let failure = error as? WUSTFailure {
            guard case .network(let code) = failure.reason else { return false }
            return transient(URLError(code))
        }
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else { return false }
        switch URLError.Code(rawValue: nsError.code) {
        case .timedOut, .networkConnectionLost, .notConnectedToInternet,
             .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: return true
        default: return false
        }
    }

    static func log(_ platform: String, _ stage: String, error: Error? = nil) {
        #if DEBUG
        let reason = error.map { " " + LoginDiagnostics.failure($0) } ?? ""
        LoginDiagnostics.record("learning.\(platform) \(stage)\(reason)")
        #endif
    }

    // A path change is not a new foreground visit. Keep the pending work
    // and never replenish the once-per-visit retry budget here.
    func setPathAllowed(_ value: Bool) {
        guard pathAllowed != value else { return }
        pathAllowed = value
        if value { schedule() }
        else {
            timer?.cancel()
            timer = nil
        }
    }

    func setActive(_ value: Bool) {
        guard active != value else { return }
        active = value
        if value { schedule() }
        else {
            timer?.cancel()
            timer = nil
            attempted = false
        }
    }

    func cancel() {
        timer?.cancel()
        timer = nil
        pending = nil
    }

    func failed(_ error: Error, retry: @escaping @MainActor () -> Void) {
        cancel()
        guard Self.transient(error) else {
            Self.log(platform, "retryIneligible")
            return
        }
        if attempted { Self.log(platform, "retryDeferredUntilNextVisit") }
        else if !active { Self.log(platform, "retryWaitingForForeground") }
        pending = retry
        schedule()
    }

    private func schedule() {
        guard active, pathAllowed, !attempted, pending != nil, timer == nil else { return }
        Self.log(platform, "retryScheduled")
        timer = Task { [weak self, delay] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, let self, let retry = self.pending else { return }
            self.attempted = true
            Self.log(self.platform, "retryDispatched")
            self.cancel()
            retry()
        }
    }
}

/// A forced refresh joins a task fetch, but still needs data after login-only work.
@MainActor
struct LearningRequest {
    // Clear follows cancellation. Drain a write already inside the lock, while a
    // queued write must recheck cancellation before touching the account file.
    private nonisolated static let mutations = NSLock()

    @concurrent
    nonisolated static func write<Value: Sendable>(_ operation: @Sendable () throws -> Value) async throws -> Value {
        try mutations.withLock {
            try Task.checkCancellation()
            return try operation()
        }
    }

    nonisolated static func clear<Value>(_ operation: () throws -> Value) rethrows -> Value {
        try mutations.withLock(operation)
    }

    @concurrent
    nonisolated static func cached<Value: Sendable>(_ read: @Sendable () throws -> Value?) async -> Value? {
        guard !Task.isCancelled else { return nil }
        return try? read()
    }

    let restoreOnly: Bool
    let task: Task<Void, Never>

    func needsFetchAfterJoining() async -> Bool {
        await task.value
        return restoreOnly && !task.isCancelled && !Task.isCancelled
    }
}

@MainActor
final class LearningPreloader {
    enum Platform: CaseIterable {
        case chaoxing, weLearn, zhihuishu, educg, pta
    }

    static func allowsPrefetch(connected: Bool, constrained: Bool, weakLink: Bool) -> Bool {
        connected && !constrained && !weakLink
    }

    static func isFresh(_ date: Date?, now: Date = .now) -> Bool {
        guard let date else { return false }
        return (0..<900).contains(now.timeIntervalSince(date))
    }

    // Called outside login recovery. A missing list is a partial result, never
    // evidence of completion. Only re-read a complete, unexpectedly empty set.
    static func confirmTasks<Value>(
        _ first: Value, populated: Bool,
        completeEmpty: (Value) -> Bool,
        recheck: () async throws -> Value
    ) async throws -> Value {
        try await AcademicResult.confirm(hasRows: { !completeEmpty($0) },
                                         previouslyPopulated: { populated }) { confirming in
            if confirming { return try await recheck() }
            return first
        }
    }

    private var completed = Set<Platform>()
    private var running: [Platform: Task<Void, Never>] = [:]

    private var pendingStart: Task<Void, Never>?

    func resume(
        after delay: Duration = .zero,
        allowed: @escaping @MainActor () -> Bool = { !ProcessInfo.processInfo.isLowPowerModeEnabled },
        prepare: @escaping @MainActor (Platform) async -> Void = { _ in },
        load: @escaping @MainActor (Platform) async -> Void
    ) {
        guard allowed(), pendingStart == nil else { return }
        if delay > .zero {
            guard Platform.allCases.contains(where: { !completed.contains($0) && running[$0] == nil }) else { return }
            // A second good-path event must not extend the wait. A weak path cancels it.
            pendingStart = Task(priority: .utility) { [weak self] in
                do { try await Task.sleep(for: delay) } catch { return }
                guard !Task.isCancelled, let self else { return }
                pendingStart = nil
                resume(allowed: allowed, prepare: prepare, load: load)
            }
            return
        }
        let remaining = Platform.allCases.filter { !completed.contains($0) && running[$0] == nil }
        for platform in remaining {
            running[platform] = Task(priority: .utility) {
                guard !Task.isCancelled else { return }
                defer {
                    // A resumed pass may already own this platform's slot.
                    if !Task.isCancelled { running[platform] = nil }
                }
                guard allowed() else { return }
                await prepare(platform)
                guard !Task.isCancelled, allowed() else { return }
                await load(platform)
                if !Task.isCancelled { completed.insert(platform) }
            }
        }
    }

    func pause() {
        pendingStart?.cancel()
        pendingStart = nil
        for task in running.values { task.cancel() }
        running.removeAll()
    }

    func stop() {
        pause()
        completed = Set(Platform.allCases)
    }
}

@MainActor
@Observable
final class ChaoxingTaskStore {
    nonisolated struct Snapshot: Sendable {
        let tasks: [ChaoxingCourseTask]
        let missing: [ChaoxingCourseTasks.MissingList]
    }

    nonisolated static let key = "chaoxing.courseTasks"
    private let cache: CampusCache
    private(set) var deadlines: [Date]?
    @ObservationIgnored private var request: Task<Snapshot, Error>?

    init(cache: CampusCache) { self.cache = cache }

    func cached() async -> Snapshot? {
        guard let rows = await cache.read([ChaoxingCourseTask].self, key: Self.key, query: true) else { return nil }
        if !Task.isCancelled, deadlines == nil { deadlines = rows.compactMap(\.deadline) }
        return Snapshot(tasks: rows, missing: [])
    }

    func load(force: Bool, fetch: @escaping @MainActor (_ confirming: Bool) async throws -> Snapshot) async throws -> Snapshot {
        try Task.checkCancellation()
        if let request { return try await request.value }
        if !force, LearningPreloader.isFresh(await cache.modificationDate(key: Self.key, query: true)),
           let snapshot = await cached() { return snapshot }
        try Task.checkCancellation()
        // A page may have started a request while the cache actor was reading.
        if let request { return try await request.value }
        let task = Task {
            defer { if !Task.isCancelled { request = nil } }
            let token = await cache.state()
            try Task.checkCancellation()
            let first = try await fetch(false)
            try Task.checkCancellation()
            let previous = first.tasks.isEmpty ? await cached() : nil
            let result = try await LearningPreloader.confirmTasks(
                first, populated: previous?.tasks.isEmpty == false,
                completeEmpty: { $0.tasks.isEmpty && $0.missing.isEmpty }
            ) {
                guard await cache.state().generation == token.generation else { throw CancellationError() }
                try Task.checkCancellation()
                return try await fetch(true)
            }
            guard await cache.state().generation == token.generation else { throw CancellationError() }
            try Task.checkCancellation()
            if !result.missing.isEmpty {
                if result.tasks.isEmpty, let previous {
                    return Snapshot(tasks: previous.tasks, missing: result.missing)
                }
                return result
            }
            await cache.write(result.tasks, key: Self.key, query: true, expected: token)
            guard await cache.state().generation == token.generation else { throw CancellationError() }
            try Task.checkCancellation()
            deadlines = result.tasks.compactMap(\.deadline)
            return result
        }
        request = task
        return try await task.value
    }

    func cancel() {
        deadlines = nil
        request?.cancel()
        request = nil
    }
}
