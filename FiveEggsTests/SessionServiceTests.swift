import CoreGraphics
import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct SessionServiceTests {
    // Three consumers of the same five queries, with responses held until all
    // consumers have subscribed. Count underlying reads, not HTTP redirects.
    @Test(.timeLimit(.minutes(1)))
    func startupBurstSharesOnlyMatchingQueries() async throws {
        let queries = Array(repeating: Array(0..<5), count: 3).flatMap { $0 }
        for shared in [false, true] {
            let service = SharedCampusRead<Int, Int>()
            defer { service.close() }
            var pending: [CheckedContinuation<Void, Never>] = []
            let jobs = queries.enumerated().map { index, query in
                Task {
                    try await service.load(shared ? query : index, generation: 0) {
                        await withCheckedContinuation { pending.append($0) }
                        return query
                    }
                }
            }
            let deadline = ContinuousClock.now + .seconds(5)
            while service.started + service.joined < jobs.count || pending.count < service.started {
                if ContinuousClock.now >= deadline {
                    jobs.forEach { $0.cancel() }
                    pending.forEach { $0.resume() }
                    Issue.record("Incomplete burst")
                    return
                }
                await Task.yield()
            }
            let expected = shared ? 5 : 15
            #expect(service.started == expected)
            #expect(service.peak == expected)
            #expect(service.joined == jobs.count - expected)
            pending.forEach { $0.resume() }
            for (job, query) in zip(jobs, queries) {
                let value = try await job.value
                #expect(value == query)
            }
        }
    }

    @Test func readReportExcludesUntrustedContext() {
        let marker = UUID().uuidString
        let error = URLError(.timedOut, userInfo: [NSLocalizedDescriptionKey: marker,
                                                   NSURLErrorFailingURLErrorKey: URL(string: "https://example.org/?ticket=" + marker)!])
        #expect(!campusErrorMessage(error).contains(marker))
        #expect(!campusErrorMessage(NSError(domain: "fixture", code: 3,
                                            userInfo: [NSLocalizedDescriptionKey: marker])).contains(marker))
        for operation in [WUSTOperation.timetable, .credits, .weLearnTasks] {
            let failure = operation.failure(for: error)
            let report = CampusReadReport(failure)
            #expect(report.code == WUSTErrorCode.timeout.rawValue)
            #expect(report.summary.contains(failure.diagnosticID.uuidString))
            #expect(!report.summary.contains(marker))
            #expect(!campusReadCancelled(failure))
            #expect(campusReadCancelled(operation.failure(for: URLError(.cancelled))))
        }
        #expect(campusReadCancelled(CancellationError()))
        #expect(campusReadCancelled(URLError(.cancelled)))
    }

    @Test(.timeLimit(.minutes(1)))
    func manualRefreshPromotesSharedReadWithoutRestarting() async throws {
        let service = SharedCampusRead<Int, TaskPriority>()
        defer { service.close() }
        let ready = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        let preload = Task(priority: .utility) {
            try await service.load(1, generation: 0) {
                ready.continuation.finish()
                for await _ in gate.stream {}
                return Task.currentPriority
            }
        }
        for await _ in ready.stream {}
        let manual = Task(priority: .utility) {
            try await CampusSession.$isManualRefresh.withValue(true) {
                try await service.load(1, generation: 0) {
                    Issue.record("Manual refresh started another read")
                    return .utility
                }
            }
        }
        for _ in 0..<1000 where service.joined == 0 { await Task.yield() }
        gate.continuation.finish()
        let priority = try await manual.value
        #expect(try await preload.value == priority)
        #expect(service.started == 1 && service.joined == 1)
        if #available(iOS 26, macOS 26, visionOS 26, *) {
            #expect(priority >= .userInitiated)
        }
    }

    @Test func loanEmptyRequiresIndependentEvidence() async throws {
        let full = try ReviewSamples.loans(1)
        let empty = LibraryPage<LibraryLoan>(currentPage: 1, pageSize: 20, totalPages: 0, totalItems: 0, items: [])
        var reads: [Bool] = []
        var checks = 0
        func run(prior: Bool, second: LibraryPage<LibraryLoan>, count: Int?) async throws -> LibraryPage<LibraryLoan> {
            reads = []
            checks = 0
            return try await AcademicResult.confirmedLoans(page: 1, previouslyPopulated: { prior },
                read: { retry in reads.append(retry); return retry ? second : empty },
                count: { checks += 1; return count })
        }
        let first = try await run(prior: false, second: empty, count: 0)
        #expect(first.items.isEmpty && reads == [false] && checks == 1)
        await #expect(throws: LibraryError.invalidPayload) {
            try await run(prior: false, second: empty, count: nil)
        }
        await #expect(throws: LibraryError.invalidPayload) {
            try await run(prior: true, second: empty, count: 2)
        }
        #expect(reads == [false, true] && checks == 1)
        let recovered = try await run(prior: true, second: full, count: nil)
        #expect(recovered == full && checks == 0)
        let returned = try await run(prior: true, second: empty, count: 0)
        #expect(returned.items.isEmpty && reads == [false, true] && checks == 1)
    }

    @Test func academicEmptyEvidenceIsScoped() throws {
        let query = GradeQuery(courseName: "test")
        let grades = GradeReport(query: query, columns: ["开课学期", "课程编号", "课程名称", "成绩"], records: [])
        #expect(try !AcademicResult.hasGrades(grades, for: query))
        #expect(throws: GradeError.selectionNotReflected) { try AcademicResult.hasGrades(grades, for: GradeQuery()) }
        #expect(throws: GradeError.invalidTableStructure) {
            try AcademicResult.hasGrades(.init(query: query, columns: [], records: []), for: query)
        }
        let exam = ExamQuery(termID: "A")
        let columns = ["学年学期", "课程编号", "课程名称", "周次", "星期", "节次", "时间", "座位号", "场地", "校区"]
        let central = ExamArrangementList(source: .centralized, columns: columns + ["考试场次"], arrangements: [])
        let other = ExamArrangementList(source: .selfRequested, columns: columns, arrangements: [])
        let malformed = ExamArrangementList(source: .selfRequested, columns: ["课程名称"], arrangements: [])
        #expect(try !AcademicResult.hasExams(.init(query: exam, lists: [central, other]), for: exam))
        for incomplete in [[], [central], [central, central], [central, malformed]] {
            #expect(throws: ExamError.invalidTableStructure) {
                try AcademicResult.hasExams(.init(query: exam, lists: incomplete), for: exam)
            }
        }
    }

    @Test func invalidSecondResponseCannotConfirmClearingGrades() async {
        let query = GradeQuery()
        var reads = 0
        await #expect(throws: GradeError.invalidTableStructure) {
            try await AcademicResult.confirm(hasRows: { try AcademicResult.hasGrades($0, for: query) },
                                             previouslyPopulated: { true }) { confirming in
                reads += 1
                let columns = confirming ? [] : ["开课学期", "课程编号", "课程名称", "成绩"]
                return GradeReport(query: query, columns: columns, records: [])
            }
        }
        #expect(reads == 2)
    }

    @Test func cancellationDuringConfirmationDoesNotReadAgain() async {
        let started = AsyncStream<Void>.makeStream()
        var reads = 0
        let task = Task {
            try await AcademicResult.confirm(hasRows: { $0 > 0 }, previouslyPopulated: {
                started.continuation.finish()
                return true
            }) { _ in reads += 1; return 0 }
        }
        for await _ in started.stream {}
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(reads == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func sharedReadCancelsOnlyAfterLastSubscriberLeaves() async throws {
        let service = SharedCampusRead<Int, Int>()
        defer { service.close() }
        let started = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let first = Task {
            try await service.load(1, generation: 0) {
                started.continuation.finish()
                for await _ in gate.stream {}
                try Task.checkCancellation()
                return 42
            }
        }
        for await _ in started.stream {}
        let cancelFirst = Task {
            first.cancel()
            await #expect(throws: CancellationError.self) { try await first.value }
            gate.continuation.finish()
        }
        let joined = try await service.load(1, generation: 0) { 0 }
        await cancelFirst.value
        #expect(joined == 42)

        let pending = AsyncStream<Void>.makeStream()
        let stopped = AsyncStream<Void>.makeStream()
        let last = Task {
            try await service.load(1, generation: 0) {
                pending.continuation.finish()
                defer { stopped.continuation.finish() }
                try await Task.sleep(for: .seconds(30))
                Issue.record("The last cancellation did not stop the fetch")
                return 0
            }
        }
        for await _ in pending.stream {}
        last.cancel()
        await #expect(throws: CancellationError.self) { try await last.value }
        for await _ in stopped.stream {}
        #expect(try await service.load(1, generation: 0) { 99 } == 99)
    }

    @Test func profileRefreshAndClose() async throws {
        var saved: String?
        let service = CampusProfileService(cached: "old") { saved = $0 }
        #expect(service.nickname == "old")
        try await service.refresh { "new" }
        #expect(saved == "new")
        await #expect(throws: CancellationError.self) {
            try await service.refresh { service.close(); return "late" }
        }
        #expect(service.nickname == "new")
        #expect(saved == "new")
    }

    @Test func identityCodeLifetimeAndCoalescing() async throws {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        let image = try #require(context?.makeImage())
        var now = Date.now
        var calls = 0
        let service = IdentityCodeService(now: { now })
        func fetch() async throws -> CampusIdentityCode {
            calls += 1
            await Task.yield()
            return CampusIdentityCode(image: image, sceneName: "", fetchedAt: now, expiresAt: now.addingTimeInterval(10))
        }
        let one = Task { try await service.load(refreshing: nil, fetch: fetch) }
        let two = try await service.load(refreshing: nil, fetch: fetch)
        _ = try await one.value
        _ = try await service.load(refreshing: nil, fetch: fetch)
        #expect(calls == 1)
        #expect(service.prefetchDate(for: two) == two.expiresAt.addingTimeInterval(-4))
        now.addTimeInterval(1)
        let next = try await service.load(refreshing: two) {
            now.addTimeInterval(4)
            return try await fetch()
        }
        #expect(service.prefetchDate(for: next) == next.expiresAt.addingTimeInterval(-5))
        now = two.expiresAt
        #expect(service.cached?.fetchedAt == next.fetchedAt)
        #expect(calls == 2)
        now.addTimeInterval(10)
        #expect(service.cached == nil)
        _ = try await service.load(refreshing: nil, fetch: fetch)
        #expect(calls == 3)
        now.addTimeInterval(10)
        await #expect(throws: CancellationError.self) {
            try await service.load(refreshing: nil) {
                service.close()
                return try await fetch()
            }
        }
        #expect(service.cached == nil)
    }

    @Test func cancellationAndCloseResumeEachWaiterOnce() async throws {
        let queue = VerificationQueue<Int>()
        let one = Task { try await queue.wait { true } }
        let two = Task { try await queue.wait { true } }
        while queue.count < 2 { await Task.yield() }
        one.cancel()
        await #expect(throws: CancellationError.self) { try await one.value }
        #expect(queue.count == 1)
        queue.finish(.success(42))
        #expect(try await two.value == 42)
        let three = Task { try await queue.wait { true } }
        while queue.count == 0 { await Task.yield() }
        queue.cancelAll()
        queue.cancelAll()
        await #expect(throws: CancellationError.self) { try await three.value }
        #expect(queue.count == 0)
    }

    @Test func profileRetryAndSingleCompletion() async throws {
        let coordinator = LoginCoordinator()
        let attempt = LoginCoordinator.Attempt(client: try makeCampusLoginClient(username: "test"),
                                               password: nil, studentID: "test", allowPasswordless: true)
        var calls = 0
        var saves = 0
        let operation = LoginCompletion(fetch: {
            calls += 1
            if calls == 1 { throw WUSTLoginClientError.teachingSessionUnavailable }
            return StudentProfile(studentID: "test")
        }, cached: { _ in nil }, save: { _ in saves += 1; return nil })
        guard case .retry = await coordinator.finish(attempt, operation: operation) else {
            Issue.record("Expected retry"); return
        }
        let retry = try #require(coordinator.pending)
        guard case .success = await coordinator.finish(retry, operation: operation) else {
            Issue.record("Expected success"); return
        }
        guard case .cancelled = await coordinator.finish(retry, operation: operation) else {
            Issue.record("Duplicate completion"); return
        }
        #expect(saves == 1)
        #expect(calls == 2)
        #expect(coordinator.pending == nil)
    }

    @Test func profileFallbackPolicies() async {
        var saves = 0
        var failure: Error = WUSTLoginClientError.teachingSessionUnavailable
        let operation = LoginCompletion(fetch: { throw failure }, cached: { StudentProfile(studentID: $0) },
                                        save: { _ in saves += 1; return nil })
        _ = await operation.run(studentID: "A", allowPasswordless: true, web: false)
        _ = await operation.run(studentID: "A", allowPasswordless: false, web: true)
        _ = await operation.run(studentID: nil, allowPasswordless: false, web: false)
        #expect(saves == 1)
        failure = URLError(.timedOut)
        _ = await operation.run(studentID: "A", allowPasswordless: false, web: false)
        _ = await operation.run(studentID: "A", allowPasswordless: true, web: false)
        _ = await operation.run(studentID: "A", allowPasswordless: false, web: true)
        #expect(saves == 2)
        let failing = LoginCompletion(fetch: { StudentProfile(studentID: "A") }, cached: { _ in nil },
                                      save: { _ in throw CocoaError(.fileWriteUnknown) })
        guard case .failed(WUSTLoginClientError.studentIDMismatch, false) =
                await failing.run(studentID: "B", allowPasswordless: false, web: true) else {
            Issue.record("Mismatched account"); return
        }
        guard case .failed(_, true) = await failing.run(studentID: "A", allowPasswordless: false, web: false) else {
            Issue.record("Expected save error"); return
        }
    }
}
