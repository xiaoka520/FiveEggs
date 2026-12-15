import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct LearningSyncTests {
    @Test func optInMigrationIsolationAndRemoval() throws {
        let id = UUID().uuidString
        let sync = LearningSync(studentID: id)
        let other = LearningSync(studentID: UUID().uuidString)
        let store = LearningSessionStore<String>(service: "welearn", studentID: id)
        defer {
            try? sync.setEnabled(false)
            try? sync.removeCloudItems()
            _ = store.deleteSnapshot()
        }
        #expect(!sync.enabled)
        try store.save("local")
        try sync.setEnabled(true, campusPassword: "example")
        #expect(try store.snapshot() == "local")
        #expect(try sync.credential(.chaoxing)?.account == id)
        try sync.save(.welearn, account: "demo", password: "example2")
        #expect(try sync.credential(.welearn)?.account == "demo")
        #expect(try sync.credential(.zhihuishu) == nil)
        #expect(try other.credential(.welearn) == nil)
        try store.save("updated")
        try sync.setEnabled(false)
        #expect(try store.snapshot() == "updated")
        #expect(try sync.credential(.welearn) == nil)
        try sync.removeCloudItems()
        try sync.setEnabled(true)
        #expect(try sync.credential(.welearn) == nil)
        #expect(try sync.credential(.chaoxing) == nil)
    }

    @Test func expirationPreservesPasswordUntilPlatformLogout() async throws {
        let id = UUID().uuidString
        let sync = LearningSync(studentID: id)
        let store = ZhihuishuStore(studentID: id)
        let session = ZhihuishuSession(studentID: id)
        defer {
            session.close()
            try? sync.setEnabled(false)
            try? sync.removeCloudItems()
            _ = store.deleteSnapshot()
        }
        try sync.setEnabled(true)
        try sync.save(.zhihuishu, account: id, password: "example")
        try sync.save(.welearn, account: "example", password: "other")
        let expired = try JSONDecoder().decode(ZhihuishuSessionSnapshot.self,
            from: Data("{\"studentID\":\"\(id)\",\"cookies\":[]}".utf8))
        try store.save(expired)
        #expect(try store.matches(expired))
        session.refresh()
        while session.loading { await Task.yield() }
        #expect(session.needsLogin)
        #expect(try store.snapshot() == nil)
        #expect(try sync.credential(.zhihuishu)?.account == id)
        session.signOut()
        #expect(try sync.credential(.zhihuishu) == nil)
        #expect(try sync.credential(.welearn)?.account == "example")
    }

    @Test func chaoxingScopeAndExpiry() throws {
        func cookie(_ domain: String) throws -> HTTPCookie {
            try #require(HTTPCookie(properties: [.name: "demo", .value: "test", .domain: domain,
                .path: "/", .expires: Date.now.addingTimeInterval(60)]))
        }
        for domain in ["auth.wust.edu.cn", "chaoxing.com.example.org", "notchaoxing.com"] {
            #expect(ChaoxingCookie(try cookie(domain)) == nil)
        }
        let entry = try #require(ChaoxingCookie(try cookie(".chaoxing.com")))
        #expect(entry.restore(at: .now)?.isSecure == true)
        #expect(entry.restore(at: .now.addingTimeInterval(120)) == nil)
    }
}
