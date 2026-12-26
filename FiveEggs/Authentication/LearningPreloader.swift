import Foundation
import Observation
import WUSTFoundation

/// Network retries run once per foreground visit. Storage retries stay inside the original task.
@MainActor
final class LearningLoginRetry {
    private var active = false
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
        guard active, !attempted, pending != nil, timer == nil else { return }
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

@MainActor
final class LearningPreloader {
    enum Platform: CaseIterable {
        case chaoxing, weLearn, zhihuishu, educg, pta
    }

    static func isFresh(_ date: Date?, now: Date = .now) -> Bool {
        guard let date else { return false }
        return (0..<900).contains(now.timeIntervalSince(date))
    }

    private var completed = Set<Platform>()
    private var running: [Platform: Task<Void, Never>] = [:]

    // Each platform waits only for its own login. Shared fetches survive a pause.
    func resume(
        allowed: @escaping @MainActor () -> Bool = { !ProcessInfo.processInfo.isLowPowerModeEnabled },
        load: @escaping @MainActor (Platform) async -> Void
    ) {
        guard allowed() else { return }
        for platform in Platform.allCases where !completed.contains(platform) && running[platform] == nil {
            running[platform] = Task(priority: .utility) {
                guard !Task.isCancelled else { return }
                if allowed() {
                    await load(platform)
                    // A resumed pass may already own this platform's slot.
                    guard !Task.isCancelled else { return }
                    completed.insert(platform)
                }
                running[platform] = nil
            }
        }
    }

    func pause() {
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

    func load(force: Bool, fetch: @escaping @MainActor () async throws -> Snapshot) async throws -> Snapshot {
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
            let result = try await fetch()
            try Task.checkCancellation()
            deadlines = result.tasks.compactMap(\.deadline)
            if result.missing.isEmpty {
                await cache.write(result.tasks, key: Self.key, query: true, expected: token)
            }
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
