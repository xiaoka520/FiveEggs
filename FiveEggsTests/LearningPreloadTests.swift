import Darwin
import Foundation
import Testing
@testable import FiveEggs
@testable import WUSTFoundation

@MainActor
struct LearningPreloadTests {
    #if DEBUG
    @Test func trafficCountsHopsAndDoesNotExportInputs() {
        var sample = StartupTraffic.Sample()
        sample.record("Task <private>.<1> resuming, timeouts", second: 0)
        sample.record("Task <private>.<1> sent request, private", second: 0)
        sample.record("Task <private>.<1> received response, status 302", second: 0)
        sample.record("Task <private>.<1> sent request, private", second: 1)
        sample.record("Task <private>.<2> sent request, private", second: 1)
        sample.record("Task <private>.<2> completed with error private", second: 1)
        sample.record("Task <private>.<1> received response, status 200", second: 1)
        sample.record("Task <private>.<3> sent request, private", second: 15)
        #expect(sample.summary.contains("resumed=1 sent=3 responses=2 unmatched=0 pending=0 peakToHeaders=2"))
        #expect(!sample.summary.contains("private"))
    }
    #endif

    @Test func cancelledCacheWriteNeverStarts() async throws {
        let queued = Task { try await LearningRequest.write { true } }
        queued.cancel()
        do {
            _ = try await queued.value
            Issue.record("Cancelled mutation executed")
        } catch is CancellationError {}
        let onMain = try await LearningRequest.write { Thread.isMainThread }
        #expect(!onMain)
    }

    @Test func cacheReadLeavesMainThread() async {
        let onMain = await LearningRequest.cached { Thread.isMainThread }
        #expect(onMain == false)
    }

    @Test func retryChecksBridgedNetworkErrorDomain() {
        let timeout = WUSTOperation.weLearnTasks.failure(for: URLError(.timedOut))
        #expect(LearningLoginRetry.transient(timeout))
        #expect(!LearningLoginRetry.transient(WUSTOperation.weLearnTasks.failure(for: URLError(.serverCertificateUntrusted))))
        #expect(!LearningLoginRetry.transient(WUSTOperation.zhihuishuCourses.failure(for: WUSTFailureReason.maintenance)))
        let code = URLError.timedOut.rawValue
        #expect(LearningLoginRetry.transient(NSError(domain: NSURLErrorDomain, code: code)))
        #expect(!LearningLoginRetry.transient(NSError(domain: "other", code: code)))
    }

    #if DEBUG
    @Test func learningLoginDiagnosticsExcludeErrorPayloads() {
        let marker = UUID().uuidString
        let error = NSError(domain: "sensitive-domain", code: 42,
                            userInfo: [NSLocalizedDescriptionKey: "sensitive-message"])
        LoginDiagnostics.$requestID.withValue(marker) {
            for platform in ["chaoxing", "zhihuishu", "welearn", "educg", "pta"] {
                LearningLoginRetry.log(platform, "failed", error: error)
            }
        }
        let lines = UserDefaults.standard.stringArray(forKey: "campus.login.diagnostics") ?? []
        let events = lines.filter { $0.contains(marker) }
        #expect(events.count == 5)
        #expect(events.allSatisfy { $0.contains("code=42") && !$0.contains("sensitive") })
    }
    #endif

    @Test func educgOnlyTrustsEmptyResultsAfterPanelRefresh() throws {
        let old = try JSONDecoder().decode(EducgTaskCache.Entry.self,
                                           from: Data(#"{"tasks":[],"fetchedAt":100}"#.utf8))
        #expect(!old.canDisplay)
        #expect(old.freshnessDate == nil)

        let current = EducgTaskCache.Entry(tasks: [], fetchedAt: .now)
        let restored = try JSONDecoder().decode(EducgTaskCache.Entry.self, from: JSONEncoder().encode(current))
        #expect(restored.canDisplay)
        #expect(LearningPreloader.isFresh(restored.freshnessDate))
    }

    @Test func joiningRefreshOnlyFetchesAfterRestore() async {
        let fetch = LearningRequest(restoreOnly: false, task: Task {})
        let restore = LearningRequest(restoreOnly: true, task: Task {})
        #expect(await !fetch.needsFetchAfterJoining())
        #expect(await restore.needsFetchAfterJoining())
        let pending = LearningRequest(restoreOnly: true, task: Task { await Task.yield() })
        pending.task.cancel()
        #expect(await !pending.needsFetchAfterJoining())
    }

    @Test func modelWorkSerializesAndReleasesAfterFailure() async throws {
        let queue = CaptchaModelQueue()
        var active = 0
        var peak = 0
        let workers = (0..<5).map { index in
            Task {
                try await queue.recognize {
                    active += 1
                    peak = max(peak, active)
                    defer { active -= 1 }
                    try await Task.sleep(for: .milliseconds(5))
                    if index == 0 { throw URLError(.cannotDecodeContentData) }
                    return String(index)
                }
            }
        }
        for (index, worker) in workers.enumerated() {
            let result = try? await worker.value
            #expect(result == (index == 0 ? nil : String(index)))
        }
        #expect(peak == 1)
        #expect(active == 0)
    }

    @Test func weakLinkCancelsPendingStart() async throws {
        let scheduler = LearningPreloader()
        defer { scheduler.stop() }
        var visits = [LearningPreloader.Platform]()
        func schedule() {
            scheduler.resume(after: .milliseconds(30), allowed: { true }) { visits.append($0) }
        }
        schedule()
        scheduler.pause()
        try await Task.sleep(for: .milliseconds(60))
        #expect(visits.isEmpty)
        schedule()
        schedule()
        for _ in 0..<100 where visits.count < 5 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(visits.count == 5)
        #expect(Set(visits) == Set(LearningPreloader.Platform.allCases))
    }

    @Test func pathPolicyKeepsOptionalReadsOffWeakLinks() {
        #expect(LearningPreloader.allowsPrefetch(connected: true, constrained: false, weakLink: false))
        #expect(!LearningPreloader.allowsPrefetch(connected: true, constrained: true, weakLink: false))
        #expect(!LearningPreloader.allowsPrefetch(connected: false, constrained: false, weakLink: false))
        #expect(!LearningPreloader.allowsPrefetch(connected: true, constrained: false, weakLink: true))
    }

    @Test func freshnessBoundaries() {
        let now = Date.now
        #expect(!LearningPreloader.isFresh(nil, now: now))
        #expect(!LearningPreloader.isFresh(now.addingTimeInterval(1), now: now))
        #expect(LearningPreloader.isFresh(now.addingTimeInterval(-899), now: now))
        #expect(!LearningPreloader.isFresh(now.addingTimeInterval(-900), now: now))
    }

    @Test func platformsStartIndependentlyAndOnlyOnce() async {
        let scheduler = LearningPreloader()
        defer { scheduler.stop() }
        var visits = [LearningPreloader.Platform]()
        var release = false
        var preparing = Set<LearningPreloader.Platform>()
        var active = 0
        var peak = 0
        func resume(allowed: Bool) {
            scheduler.resume(allowed: { allowed }, prepare: { platform in
                preparing.insert(platform)
            }) { platform in
                active += 1
                peak = max(peak, active)
                defer { active -= 1 }
                visits.append(platform)
                while !release && !Task.isCancelled { await Task.yield() }
            }
        }
        resume(allowed: false)
        await Task.yield()
        #expect(visits.isEmpty)
        resume(allowed: true)
        resume(allowed: true)
        for _ in 0..<1000 where preparing.count < 5 || visits.count < 5 { await Task.yield() }
        #expect(preparing.count == 5)
        #expect(visits.count == 5)
        release = true
        for _ in 0..<1000 where visits.count < 5 { await Task.yield() }
        #expect(peak == 5)
        #expect(Set(visits) == Set(LearningPreloader.Platform.allCases))
        #expect(visits.count == 5)
        await Task.yield()
        resume(allowed: true)
        await Task.yield()
        #expect(visits.count == 5)
    }

    @Test func pauseCancelsConcurrentPreloadsAndResumesOnce() async {
        let scheduler = LearningPreloader()
        defer { scheduler.stop() }
        var started = 0
        var finished = Set<LearningPreloader.Platform>()
        var release = false
        func resume() {
            scheduler.resume(allowed: { true }) { platform in
                started += 1
                while !release && !Task.isCancelled { await Task.yield() }
                if !Task.isCancelled { finished.insert(platform) }
            }
        }
        resume()
        for _ in 0..<1000 where started < 5 { await Task.yield() }
        #expect(started == 5)
        scheduler.pause()
        release = true
        resume()
        for _ in 0..<1000 where finished.count < 5 { await Task.yield() }
        #expect(finished.count == 5)
        #expect(started == 10)
    }

    @Test func pausingBeforeLoginCompletesOnlyResumesUnfinishedPlatforms() async {
        let scheduler = LearningPreloader()
        defer { scheduler.stop() }
        var visits = [LearningPreloader.Platform]()
        var ready = false
        func resume() {
            scheduler.resume(allowed: { true }, prepare: { platform in
                if platform == .chaoxing || platform == .pta {
                    while !ready && !Task.isCancelled { await Task.yield() }
                }
            }) { platform in
                if !Task.isCancelled { visits.append(platform) }
            }
        }
        resume()
        for _ in 0..<1000 where visits.count < 3 { await Task.yield() }
        scheduler.pause()
        #expect(Set(visits) == [.weLearn, .zhihuishu, .educg])
        ready = true
        resume()
        for _ in 0..<1000 where visits.count < 5 { await Task.yield() }
        #expect(visits.count == 5)
        #expect(Set(visits.suffix(2)) == [.chaoxing, .pta])
    }

    @Test func chaoxingSharesRequestsHonorsExpiryAndKeepsCompleteResults() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: UUID().uuidString, root: root)
        let store = ChaoxingTaskStore(cache: cache)
        let rows = try JSONDecoder().decode([ChaoxingCourseTask].self, from: Data(
            #"[{"courseName":"A","title":"B","icon":"exam"}]"#.utf8))
        let written = await cache.write(rows, key: ChaoxingTaskStore.key, query: true, modifiedAt: .now.addingTimeInterval(-901))
        #expect(written)
        #expect(await store.cached()?.tasks == rows)
        var calls = 0
        var release = false
        let first = Task {
            try await store.load(force: false) { _ in
                calls += 1
                while !release { await Task.yield() }
                return .init(tasks: rows, missing: [])
            }
        }
        for _ in 0..<10000 where calls == 0 { await Task.yield() }
        let joined = Task {
            try await store.load(force: false) { _ in
                Issue.record("Started a duplicate request")
                return .init(tasks: [], missing: [])
            }
        }
        await Task.yield()
        release = true
        #expect(try await first.value.tasks == rows)
        #expect(try await joined.value.tasks == rows)
        let hit = try await store.load(force: false) { _ in
            Issue.record("Fresh cache should have been used")
            return .init(tasks: [], missing: [])
        }
        #expect(hit.tasks == rows)
        let partial = try await store.load(force: true) { _ in
            calls += 1
            return .init(tasks: [], missing: [.init(courseName: "A", icon: .exam, reason: .invalidClassID)])
        }
        #expect(!partial.missing.isEmpty)
        #expect(calls == 2)
        #expect(partial.tasks == rows)
        #expect(await store.cached()?.tasks == rows)
        var reads: [Bool] = []
        let recovered = try await store.load(force: true) { checking in
            reads.append(checking)
            return .init(tasks: checking ? rows : [], missing: [])
        }
        #expect(reads == [false, true])
        #expect(recovered.tasks == rows)
        await #expect(throws: URLError.self) {
            try await store.load(force: true) { checking in
                if checking { throw URLError(.timedOut) }
                return .init(tasks: [], missing: [])
            }
        }
        #expect(await store.cached()?.tasks == rows)
        let incomplete = try await store.load(force: true) { checking in
            .init(tasks: [], missing: checking ? partial.missing : [])
        }
        #expect(incomplete.tasks == rows && !incomplete.missing.isEmpty)
        #expect(await store.cached()?.tasks == rows)
        reads = []
        let empty = try await store.load(force: true) { checking in
            reads.append(checking)
            return .init(tasks: [], missing: [])
        }
        #expect(reads == [false, true])
        #expect(empty.tasks.isEmpty)
        #expect(await store.cached()?.tasks.isEmpty == true)
    }

    @Test func confirmOnlyCompleteEmptyTasks() async throws {
        for (rows, populated) in [([1], true), ([], false)] {
            let result = try await LearningPreloader.confirmTasks(rows, populated: populated, completeEmpty: { $0.isEmpty }) {
                Issue.record("Unnecessary read")
                return []
            }
            #expect(result == rows)
        }
        let task = Task {
            try await LearningPreloader.confirmTasks([Int](), populated: true, completeEmpty: { $0.isEmpty }) {
                Issue.record("Cancelled request must not recheck")
                return []
            }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func weLearnCacheIsLocalSurvivesExpiryAndClearsOnLogout() throws {
        let id = UUID().uuidString
        let cache = WeLearnTaskCache(studentID: id)
        defer { try? cache.clear() }
        let row = WeLearnTaskRow(.init(courseID: "1", courseName: "English", taskID: "2",
                                       title: "Reading", kind: "test", deadline: nil))
        let a = try JSONDecoder().decode(WeLearnSessionSnapshot.self, from: Data(#"{"account":"a","cookies":[]}"#.utf8))
        let b = try JSONDecoder().decode(WeLearnSessionSnapshot.self, from: Data(#"{"account":"b","cookies":[]}"#.utf8))
        let fetchedAt = Date.now.addingTimeInterval(-901)
        try cache.write([row], at: fetchedAt, account: "a", session: a)
        #expect(try cache.read(session: a)?.rows == [row])
        try cache.renew(from: a, to: b, account: "b")
        #expect(try cache.read(session: b) == nil)
        let renewed = try JSONDecoder().decode(WeLearnSessionSnapshot.self, from: Data(
            #"{"account":"a","cookies":[{"name":"test","value":"new","domain":"welearn.sflep.com","path":"/"}]}"#.utf8))
        try cache.renew(from: a, to: renewed, account: "a")
        #expect(try cache.read(session: renewed)?.fetchedAt == fetchedAt)
        #expect(try cache.read(session: a) == nil)
        #expect((try? WeLearnTaskCache(studentID: UUID().uuidString).read(session: a)) == nil)
        let session = WeLearnSession(studentID: id)
        session.signOut(explicit: false)
        session.refreshOnAppear()
        #expect(session.tasks == [row])
        session.signOut()
        #expect(session.tasks == nil)
        #expect((try? cache.read(session: nil)) == nil)
    }
}

@MainActor
struct LearningLoginRetryTests {
    @Test func storageReadRetriesFailureOrPendingSyncOnlyOnce() async throws {
        let retry = LearningLoginRetry(delay: .milliseconds(1))
        var reads = 0
        let restored = try await retry.readWithRetry {
            reads += 1
            if reads == 1 { throw CocoaError(.fileReadNoPermission) }
            return true
        }
        #expect(restored && reads == 2)
        reads = 0
        let synced = try await retry.readWithRetry(pending: { $0 == nil }) { () -> Bool? in
            reads += 1
            return reads == 1 ? nil : true
        }
        #expect(synced == true && reads == 2)
        reads = 0
        let denied = try await retry.readWithRetry(pending: { $0 == nil }) { () -> Bool? in
            reads += 1
            return false
        }
        #expect(denied == false && reads == 1)
        reads = 0
        await #expect(throws: CocoaError.self) {
            try await retry.readWithRetry { () -> Bool in
                reads += 1
                throw CocoaError(.fileReadNoPermission)
            }
        }
        #expect(reads == 2)
    }

    @Test func cancellingRestoreStopsPendingKeychainRead() async {
        let retry = LearningLoginRetry(delay: .seconds(5))
        var reads = 0
        let task = Task {
            try await retry.readWithRetry(pending: { !$0 }) {
                reads += 1
                return false
            }
        }
        while reads == 0 { await Task.yield() }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(reads == 1)
    }

    @Test func retryOnlyTransportErrors() {
        #expect(LearningLoginRetry.transient(URLError(.timedOut)))
        #expect(LearningLoginRetry.transient(URLError(.networkConnectionLost)))
        #expect(!LearningLoginRetry.transient(URLError(.userAuthenticationRequired)))
        #expect(!LearningLoginRetry.transient(URLError(.cancelled)))
        #expect(!LearningLoginRetry.transient(CancellationError()))
    }

    // A loopback listener accepts the TCP handshake but never sends headers.
    // Exercise the actual URLSession timeout without touching a user's network.
    @Test(.timeLimit(.minutes(1)))
    func loopbackTimeoutWaitsForHealthyPath() async throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        try #require(fd >= 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(address.sin_len)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, length) == 0 && listen(fd, 1) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        try #require(bound)
        let url = try #require(URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/"))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let retry = LearningLoginRetry(delay: .milliseconds(20))
        retry.setActive(true)
        retry.setPathAllowed(true)
        var attempts = 0
        do {
            _ = try await session.data(for: URLRequest(url: url, timeoutInterval: 0.35))
            Issue.record("Unexpected response")
        } catch {
            try #require((error as? URLError)?.code == .timedOut)
            retry.failed(error) { attempts += 1 }
        }
        retry.setPathAllowed(false)
        try await Task.sleep(for: .milliseconds(80))
        #expect(attempts == 0)
        retry.setPathAllowed(true)
        retry.setPathAllowed(true)
        try await Task.sleep(for: .milliseconds(120))
        #expect(attempts == 1)
    }

    @Test func pathChangesPauseRetryWithoutResettingBudget() async throws {
        let retry = LearningLoginRetry(delay: .milliseconds(10))
        var count = 0
        retry.setActive(true)
        retry.failed(URLError(.timedOut)) { count += 1 }
        try await Task.sleep(for: .milliseconds(40))
        #expect(count == 0)
        retry.setPathAllowed(true)
        retry.setPathAllowed(false)
        try await Task.sleep(for: .milliseconds(40))
        #expect(count == 0)
        retry.setPathAllowed(true)
        try await Task.sleep(for: .milliseconds(60))
        #expect(count == 1)
        retry.failed(URLError(.networkConnectionLost)) { count += 1 }
        retry.setPathAllowed(false)
        retry.setPathAllowed(true)
        try await Task.sleep(for: .milliseconds(40))
        #expect(count == 1)
    }

    @Test func retryOncePerVisitAndCancelOnLogout() async throws {
        let retry = LearningLoginRetry(delay: .milliseconds(5))
        retry.setPathAllowed(true)
        var count = 0
        retry.failed(URLError(.timedOut)) { count += 1 }
        try await Task.sleep(for: .milliseconds(30))
        #expect(count == 0)
        retry.setActive(true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(count == 1)
        retry.failed(URLError(.networkConnectionLost)) { count += 1 }
        retry.setActive(true)
        try await Task.sleep(for: .milliseconds(30))
        #expect(count == 1)
        retry.setActive(false)
        retry.setActive(true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(count == 2)
        retry.setActive(false)
        retry.failed(URLError(.timedOut)) { count += 1 }
        retry.setActive(true)
        retry.cancel()
        try await Task.sleep(for: .milliseconds(30))
        #expect(count == 2)
    }
}
