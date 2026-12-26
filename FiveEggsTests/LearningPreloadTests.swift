import Foundation
import Testing
@testable import FiveEggs
@testable import WUSTFoundation

@MainActor
struct LearningPreloadTests {
    @Test func retryChecksBridgedNetworkErrorDomain() {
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
        func resume(allowed: Bool) {
            scheduler.resume(allowed: { allowed }) { platform in
                visits.append(platform)
                while !release && !Task.isCancelled { await Task.yield() }
            }
        }
        resume(allowed: false)
        await Task.yield()
        #expect(visits.isEmpty)
        resume(allowed: true)
        resume(allowed: true)
        // No platform can finish yet. All platforms must have started.
        for _ in 0..<1000 where visits.count < 5 { await Task.yield() }
        #expect(Set(visits) == Set(LearningPreloader.Platform.allCases))
        #expect(visits.count == 5)
        release = true
        await Task.yield()
        resume(allowed: true)
        await Task.yield()
        #expect(visits.count == 5)
    }

    @Test func pausingBeforeLoginCompletesOnlyResumesUnfinishedPlatforms() async {
        let scheduler = LearningPreloader()
        defer { scheduler.stop() }
        var visits = [LearningPreloader.Platform]()
        var ready = false
        func resume() {
            scheduler.resume(allowed: { true }) { platform in
                if platform == .chaoxing {
                    while !ready && !Task.isCancelled { await Task.yield() }
                }
                if !Task.isCancelled { visits.append(platform) }
            }
        }
        resume()
        for _ in 0..<1000 where visits.count < 4 { await Task.yield() }
        scheduler.pause()
        #expect(Set(visits) == [.weLearn, .zhihuishu, .educg, .pta])
        ready = true
        resume()
        for _ in 0..<1000 where visits.count < 5 { await Task.yield() }
        #expect(visits.count == 5)
        #expect(visits.last == .chaoxing)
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
            try await store.load(force: false) {
                calls += 1
                while !release { await Task.yield() }
                return .init(tasks: rows, missing: [])
            }
        }
        for _ in 0..<10000 where calls == 0 { await Task.yield() }
        let joined = Task {
            try await store.load(force: false) {
                Issue.record("Started a duplicate request")
                return .init(tasks: [], missing: [])
            }
        }
        await Task.yield()
        release = true
        #expect(try await first.value.tasks == rows)
        #expect(try await joined.value.tasks == rows)
        let hit = try await store.load(force: false) {
            Issue.record("Fresh cache should have been used")
            return .init(tasks: [], missing: [])
        }
        #expect(hit.tasks == rows)
        let partial = try await store.load(force: true) {
            calls += 1
            return .init(tasks: [], missing: [.init(courseName: "A", icon: .exam, reason: .invalidClassID)])
        }
        #expect(!partial.missing.isEmpty)
        #expect(calls == 2)
        #expect(await store.cached()?.tasks == rows)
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

    @Test func retryOncePerVisitAndCancelOnLogout() async throws {
        let retry = LearningLoginRetry(delay: .milliseconds(5))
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
