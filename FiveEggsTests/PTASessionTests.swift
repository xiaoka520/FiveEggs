import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct PTASessionTests {
    @Test func syncMigratesSessionAndRestoresDeviceRenewalOnDisable() throws {
        let store = PTASessionStore(studentID: UUID().uuidString)
        let sync = store.sync
        defer {
            try? sync.setEnabled(false)
            try? sync.removeCloudItems()
            try? sync.setRenewalLogin(.pta, account: "", password: nil)
            try? store.remove()
        }
        let snapshot = try JSONDecoder().decode(PTASessionSnapshot.self,
            from: Data(#"{"account":"a","cookies":[]}"#.utf8))
        try store.save(snapshot)
        try sync.setRenewalLogin(.pta, account: "a", password: "example")
        try sync.setEnabled(true)
        #expect(sync.syncsPTA)
        #expect(try store.matches(snapshot))
        try sync.setEnabled(false)
        try sync.removeCloudItems()
        #expect(try store.matches(snapshot))
        #expect(try sync.renewalLogin(.pta)?.password == "example")
    }

    @Test(arguments: [PTAError.captchaRequired, .mfaRequired])
    func missingSessionRetriesAfterNetworkFailureAndStopsAfterVerification(_ challenge: PTAError) async throws {
        let id = UUID().uuidString
        let sync = LearningSync(studentID: id)
        try sync.setRenewalLogin(.pta, account: "a@example.org", password: "example")
        defer { try? sync.setRenewalLogin(.pta, account: "", password: nil) }
        var attempts = 0
        let session = PTASession(studentID: id) { account, password in
            #expect(account == "a@example.org" && password == "example")
            attempts += 1
            if attempts == 1 { throw URLError(.notConnectedToInternet) }
            throw challenge
        }
        session.resumeLogin()
        session.resumeLogin()
        while session.loading { await Task.yield() }
        #expect(attempts == 1 && session.failure != nil)
        session.resumeLogin()
        while session.loading { await Task.yield() }
        #expect(session.expired)
        session.resumeLogin()
        #expect(!session.loading && attempts == 2)
        #expect(try sync.renewalLogin(.pta)?.password == "example")
        session.signOut()
        session.resumeLogin()
        #expect(!session.loading)
        #expect(try sync.renewalLogin(.pta) == nil)
    }

    @Test func officialSessionCannotReuseAnotherAccountsPasswordOrCache() async throws {
        let id = UUID().uuidString
        let store = PTASessionStore(studentID: id)
        let cache = PTATaskCache(studentID: id)
        defer {
            try? store.remove()
            try? store.sync.setRenewalLogin(.pta, account: "", password: nil)
            try? cache.clear()
        }
        let old = try JSONDecoder().decode(PTASessionSnapshot.self, from: Data(#"{"account":"a","cookies":[]}"#.utf8))
        let official = try JSONDecoder().decode(PTASessionSnapshot.self, from: Data(#"{"cookies":[]}"#.utf8))
        try cache.write([], at: .now, account: "a", session: old)
        #expect(try cache.read(session: old) != nil)
        #expect(try cache.read(session: official) == nil)
        try store.sync.setRenewalLogin(.pta, account: "a", password: "example")
        try store.save(official)
        let session = PTASession(studentID: id) { _, _ in
            Issue.record("Official login must not reuse a previous password")
            throw PTAError.loginRejected
        }
        session.resumeLogin()
        while session.loading { await Task.yield() }
        #expect(session.expired && session.entry == nil)
        #expect(try store.sync.renewalLogin(.pta) == nil)
        session.signOut()
        #expect(try store.read() == nil)
    }
}
