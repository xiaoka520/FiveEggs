import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct ZhihuishuTests {
    @Test func savedPasswordConsentIsLocalToAccountAndRevokedOnLogout() {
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
