import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct ZhihuishuTests {
    @Test func connectStartsOneSchoolLoginAndStopsForVerification() async {
        let session = ZhihuishuSession(studentID: UUID().uuidString)
        defer { session.signOut() }
        var attempts = 0
        session.prepareLogin {
            attempts += 1
            throw ZhihuishuLoginError.additionalVerificationRequired
        }
        while session.loading { await Task.yield() }
        #expect(attempts == 0)
        session.connect()
        session.connect()
        while session.loading { await Task.yield() }
        #expect(attempts == 1)
        #expect(!session.isSignedIn)
        #expect(session.needsLogin)
    }

    @Test func startupWithoutConsentDefersCacheAndSSOUntilPage() async throws {
        let id = UUID().uuidString
        let store = ZhihuishuStore(studentID: id)
        let session = ZhihuishuSession(studentID: id)
        defer { session.close() }
        try store.cache([], missing: [])
        session.prepareLogin {
            Issue.record("Startup started SSO without consent")
            return nil
        }
        while session.loading { await Task.yield() }
        #expect(session.needsLogin)
        #expect(session.tasks == nil)
        session.refreshOnAppear()
        #expect(session.tasks?.isEmpty == true)
    }

    @Test func pageJoinsStartupWhenSnapshotExpired() async throws {
        let id = UUID().uuidString
        let store = ZhihuishuStore(studentID: id)
        let session = ZhihuishuSession(studentID: id)
        defer { session.close() }
        store.allowsAutomaticLogin = true
        try store.cache([], missing: [])
        try store.save(JSONDecoder().decode(ZhihuishuSessionSnapshot.self,
            from: Data(#"{"studentID":"\#(id)","cookies":[]}"#.utf8)))
        var reads = 0
        session.prepareLogin { reads += 1; return nil }
        session.refreshOnAppear()
        #expect(session.tasks?.isEmpty == true)
        while session.loading { await Task.yield() }
        #expect(reads == 1)
        #expect(session.needsLogin)
        #expect(try store.snapshot() == nil)
    }

    @Test func refreshUsesAuthorizedSSOUntilLogout() async throws {
        let id = UUID().uuidString
        let store = ZhihuishuStore(studentID: id)
        let session = ZhihuishuSession(studentID: id)
        defer { session.close() }
        var reads = 0
        session.prepareLogin { reads += 1; return nil }
        while session.loading { await Task.yield() }
        #expect(reads == 0)
        session.grantAutomaticLogin()
        try store.save(JSONDecoder().decode(ZhihuishuSessionSnapshot.self,
            from: Data(#"{"studentID":"\#(id)","cookies":[]}"#.utf8)))
        session.refresh()
        session.refresh()
        while session.loading { await Task.yield() }
        #expect(reads == 1)
        #expect(session.needsLogin)
        session.signOut()
        session.refresh()
        while session.loading { await Task.yield() }
        #expect(reads == 1)
    }

    @Test func weLearnStartupWithoutCredentialsRequiresLogin() async {
        let session = WeLearnSession(studentID: UUID().uuidString)
        defer { session.close() }
        session.prepareLogin()
        while session.loading { await Task.yield() }
        #expect(session.needsLogin)
        #expect(session.tasks == nil)
        #expect(!session.failed)
    }

    @Test func consentDuringRestorePersistsForNextLaunch() async {
        let id = UUID().uuidString
        let first = ZhihuishuSession(studentID: id)
        first.prepareLogin { nil }
        #expect(first.loading)
        first.grantAutomaticLogin()
        while first.loading { await Task.yield() }
        first.close(preservingConsent: true)

        let next = ZhihuishuSession(studentID: id)
        defer { next.signOut() }
        #expect(next.allowsAutomaticLogin)
        #if os(iOS) || os(macOS)
        var reads = 0
        next.prepareLogin { reads += 1; return nil }
        while next.loading { await Task.yield() }
        #expect(reads == 1)
        #endif
    }

    @Test func schoolSSOConsentIsLocalToAccountAndRevokedOnLogout() {
        let id = UUID().uuidString
        let store = ZhihuishuStore(studentID: id)
        let session = ZhihuishuSession(studentID: id)
        defer { session.close() }
        #expect(!session.allowsAutomaticLogin)
        store.allowsAutomaticLogin = true
        #expect(session.allowsAutomaticLogin)
        #expect(!ZhihuishuStore(studentID: UUID().uuidString).allowsAutomaticLogin)
        session.clearTasks()
        #expect(session.allowsAutomaticLogin)
        session.signOut()
        #expect(!store.allowsAutomaticLogin)
        #expect(session.needsLogin)
    }

    @Test func consentSurvivesBeforeFirstSuccessfulLoginAndDuringReauthentication() async {
        let id = UUID().uuidString
        let first = ZhihuishuSession(studentID: id)
        let replacement = ZhihuishuSession(studentID: id)
        defer { replacement.close() }
        first.refresh()
        while first.loading { await Task.yield() }
        #expect(!first.allowsAutomaticLogin)
        first.grantAutomaticLogin()
        #expect(first.allowsAutomaticLogin)
        first.close(preservingConsent: true)
        #expect(replacement.allowsAutomaticLogin)
        replacement.signOut()
        first.grantAutomaticLogin()
        #expect(!replacement.allowsAutomaticLogin)
    }

    @Test func sameAccountReplacementKeepsSnapshotAndTasks() throws {
        let id = UUID().uuidString
        let store = ZhihuishuStore(studentID: id)
        let first = ZhihuishuSession(studentID: id)
        let replacement = ZhihuishuSession(studentID: id)
        defer { replacement.close() }
        try store.cache([], missing: [])
        let snapshot = try JSONDecoder().decode(ZhihuishuSessionSnapshot.self,
            from: Data("{\"studentID\":\"\(id)\",\"cookies\":[]}".utf8))
        try store.save(snapshot)
        first.close(preservingConsent: true, preservingSnapshot: true)
        #expect(try store.snapshot()?.studentID == id)
        #expect(try store.cachedTasks().isEmpty)
        replacement.signOut()
        #expect(try store.snapshot() == nil)
        #expect((try? store.cachedTasks()) == nil)
    }

    @Test func expiredSessionKeepsPermissionUntilExplicitLogout() async throws {
        let id = UUID().uuidString
        let store = ZhihuishuStore(studentID: id)
        let session = ZhihuishuSession(studentID: id)
        defer { session.close() }
        store.allowsAutomaticLogin = true
        let expired = try JSONDecoder().decode(ZhihuishuSessionSnapshot.self,
            from: Data("{\"studentID\":\"\(id)\",\"cookies\":[]}".utf8))
        try store.cache([], missing: [])
        try store.save(expired)
        session.refresh()
        while session.loading { await Task.yield() }
        #expect(session.needsLogin)
        #expect(session.allowsAutomaticLogin)
        #expect(try store.snapshot() == nil)
        #expect(session.tasks?.isEmpty == true)
        #expect(try store.cachedTasks().isEmpty)
        session.close()
        #expect((try? store.cachedTasks()) == nil)
        #expect(!store.allowsAutomaticLogin)
    }

    @Test func partialRefreshKeepsOnlyMissingLists() throws {
        func task(_ id: String, _ batch: String, _ kind: String, name: String = "示例") throws -> ZhihuishuCourseTask {
            try JSONDecoder().decode(ZhihuishuCourseTask.self, from: Data("""
            {"id":"\(id)","course":{"kind":"shared","name":"\(name)","courseID":"1","recruitID":"\(batch)"},
             "kind":"\(kind)","title":"同名","deadline":100,"allowsLateSubmission":false}
            """.utf8))
        }
        let old = try task("a", "1", "assignment")
        let completed = try task("b", "1", "exam")
        let other = try task("c", "2", "assignment")
        let fresh = try task("d", "1", "exam", name: "新名称")
        let prior = [old, completed, other]
        let merged = ZhihuishuSession.updatedTasks([fresh, fresh], previous: prior,
            missing: [.tasks(fresh.course, .assignment)])
        #expect(merged == [fresh, old])
        #expect(ZhihuishuSession.updatedTasks([], previous: prior, missing: [.directory(.shared)]) == prior)
        #expect(ZhihuishuSession.updatedTasks([], previous: prior, missing: [.tasks(old.course, .assignment)]) == [old])
        #expect(ZhihuishuSession.updatedTasks([], previous: prior, missing: []).isEmpty)
        #expect(!old.isExpired(at: Date(timeIntervalSinceReferenceDate: 99)))
        #expect(old.isExpired(at: Date(timeIntervalSinceReferenceDate: 100)))
    }

    @Test func accountLocalCache() async throws {
        let id = UUID().uuidString
        let store = ZhihuishuStore(studentID: id)
        let other = ZhihuishuStore(studentID: UUID().uuidString)
        let session = ZhihuishuSession(studentID: id)
        defer { session.close() }
        let rows = try JSONDecoder().decode([ZhihuishuCourseTask].self, from: Data("""
        [{"id":"test","course":{"kind":"flipped","name":"Sample","courseID":"1"},
          "kind":"assignment","title":"Test","deadline":1,"allowsLateSubmission":true}]
        """.utf8))
        try store.cache(rows, missing: [])
        try store.cache([], missing: [.directory(.shared)])
        #expect(try store.cachedTasks() == rows)
        #expect((try? other.cachedTasks()) == nil)
        #expect(!rows[0].isExpired(at: .now))
        session.refresh()
        #expect(session.tasks == rows)
        while session.loading { await Task.yield() }
        #expect(session.needsLogin)
        #expect(session.tasks == rows)
        let snapshot = try JSONDecoder().decode(ZhihuishuSessionSnapshot.self,
            from: Data("{\"studentID\":\"\(id)\",\"cookies\":[]}".utf8))
        try store.save(snapshot)
        #expect(try other.snapshot() == nil)
        session.clearTasks()
        #expect((try? store.cachedTasks()) == nil)
        #expect(try store.snapshot()?.studentID == id)
        session.signOut()
        #expect(try store.snapshot() == nil)
    }
}
