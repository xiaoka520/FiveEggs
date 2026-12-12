import CoreGraphics
import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct SessionServiceTests {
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
