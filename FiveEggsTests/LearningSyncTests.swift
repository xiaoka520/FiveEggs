import CryptoKit
import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct LearningSyncTests {
    private func oldZhihuishuKey(_ id: String) -> String {
        let digest = SHA256.hash(data: Data("zhihuishu.tasks.\(id)".utf8))
        return "zhihuishu.savedPasswordConsent.v1." + digest.map { String(format: "%02x", $0) }.joined()
    }

    @Test func legacyZhihuishuPermissionRestoresOnlyItsAccount() async throws {
        let id = UUID().uuidString
        let key = oldZhihuishuKey(id)
        let session = ZhihuishuSession(studentID: id)
        defer {
            session.signOut()
            UserDefaults.standard.removeObject(forKey: key)
        }
        UserDefaults.standard.set(true, forKey: key)
        var attempts = 0
        session.prepareLogin { attempts += 1; return nil }
        while session.loading { await Task.yield() }
        #expect(attempts == 1)
        #expect(UserDefaults.standard.object(forKey: key) == nil)
        #expect(ZhihuishuSession(studentID: id).allowsAutomaticLogin)
        #expect(!ZhihuishuSession(studentID: UUID().uuidString).allowsAutomaticLogin)
        #expect(!SchoolLearningAccess(platform: .chaoxing, studentID: id).allowsAutomaticLogin)
        session.signOut()
        try SchoolLearningAccess(platform: .zhihuishu, studentID: id).migrateLegacyConsent()
        #expect(!session.allowsAutomaticLogin)
    }

    @Test func legacyZhihuishuPermissionRespectsSyncedSignOut() throws {
        let id = UUID().uuidString
        let key = oldZhihuishuKey(id)
        let sync = LearningSync(studentID: id)
        let access = SchoolLearningAccess(platform: .zhihuishu, studentID: id)
        defer {
            try? sync.setEnabled(false)
            try? sync.removeCloudItems()
            UserDefaults.standard.removeObject(forKey: key)
            access.allowsAutomaticLogin = false
        }
        try sync.setEnabled(true)
        UserDefaults.standard.set(true, forKey: key)
        try access.migrateLegacyConsent()
        #expect(access.allowsAutomaticLogin)
        try access.setPermission(false)
        UserDefaults.standard.set(true, forKey: key)
        try access.migrateLegacyConsent()
        #expect(try access.isRevoked())
        #expect(!access.allowsAutomaticLogin)
        #expect(UserDefaults.standard.object(forKey: key) == nil)
        try sync.setEnabled(false)
        #expect(!access.allowsAutomaticLogin)
    }

    @Test func schoolConsentKeepsLegacyKeysAndStaysLocalToEachPlatform() {
        let id = UUID().uuidString
        let chaoxing = SchoolLearningAccess(platform: .chaoxing, studentID: id)
        let zhihuishu = SchoolLearningAccess(platform: .zhihuishu, studentID: id)
        let defaults = UserDefaults.standard
        func hash(_ text: String) -> String {
            SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let cx = "learning.keychain.v1." + hash(id) + ".chaoxing.connected"
        let zhs = "zhihuishu.schoolSSOConsent.v1." + hash("zhihuishu.tasks." + id)
        defer {
            defaults.removeObject(forKey: cx)
            defaults.removeObject(forKey: zhs)
        }
        defaults.set(true, forKey: cx)
        #expect(chaoxing.allowsAutomaticLogin)
        #expect(!zhihuishu.allowsAutomaticLogin)
        defaults.set(true, forKey: zhs)
        #expect(zhihuishu.allowsAutomaticLogin)
        chaoxing.allowsAutomaticLogin = false
        #expect(!defaults.bool(forKey: cx))
        #expect(zhihuishu.allowsAutomaticLogin)
        #expect(!SchoolLearningAccess(platform: .zhihuishu, studentID: "").allowsAutomaticLogin)
    }

    @Test func upgradeDoesNotExportUntilConfirmedAndPreservesRevocations() throws {
        let id = UUID().uuidString
        let sync = LearningSync(studentID: id)
        let key = "learning.keychain.v1." + SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        let cx = SchoolLearningAccess(platform: .chaoxing, studentID: id)
        let zhs = SchoolLearningAccess(platform: .zhihuishu, studentID: id)
        let cloud = LearningItem(service: "educg.credentials", studentID: id, cloud: true)
        defer {
            try? sync.setEnabled(false)
            try? sync.removeCloudItems()
            try? sync.clearDeviceLogin(.educg)
            cx.allowsAutomaticLogin = false
            zhs.allowsAutomaticLogin = false
        }
        UserDefaults.standard.set(true, forKey: key)
        cx.allowsAutomaticLogin = true
        try sync.setRenewalLogin(.educg, account: "example", password: "demo")
        #expect(!sync.syncsRenewal)
        #expect(try cloud.read() == nil)
        try sync.setEnabled(true)
        #expect(sync.syncsRenewal && sync.syncsEducg && sync.syncsPTA)
        #expect(try cloud.read() != nil)
        UserDefaults.standard.removeObject(forKey: key + ".chaoxing.connected")
        #expect(cx.allowsAutomaticLogin && !zhs.allowsAutomaticLogin)
        try sync.clearDeviceLogin(.educg)
        #expect(try sync.renewalLogin(.educg)?.account == "example")
        cx.allowsAutomaticLogin = false
        zhs.allowsAutomaticLogin = true
        try sync.setRenewalLogin(.educg, account: "", password: nil)
        try sync.setEnabled(false)
        #expect(!cx.allowsAutomaticLogin && zhs.allowsAutomaticLogin)
        #expect(try sync.renewalLogin(.educg) == nil)
        cx.allowsAutomaticLogin = true
        try sync.setRenewalLogin(.educg, account: "stale", password: "old")
        try sync.setEnabled(true)
        #expect(!cx.allowsAutomaticLogin)
        #expect(try sync.renewalLogin(.educg) == nil)
    }

    @Test func savedRenewalsAreScopedAndSurviveDisablingSync() throws {
        let sync = LearningSync(studentID: UUID().uuidString)
        defer {
            try? sync.setEnabled(false)
            try? sync.removeCloudItems()
            for platform in LearningSync.RenewalPlatform.allCases { try? sync.clearDeviceLogin(platform) }
        }
        for platform in LearningSync.RenewalPlatform.allCases {
            try sync.setRenewalLogin(platform, account: platform.rawValue, password: "example")
        }
        try sync.setEnabled(true)
        for platform in LearningSync.RenewalPlatform.allCases {
            try sync.clearDeviceLogin(platform)
            #expect(try sync.renewalLogin(platform)?.account == platform.rawValue)
        }
        try sync.setEnabled(false)
        try sync.removeCloudItems()
        for platform in LearningSync.RenewalPlatform.allCases {
            #expect(try sync.renewalLogin(platform)?.account == platform.rawValue)
        }
    }

    @Test func legacyPasswordsAreDeletionOnlyAndKeepTheirOriginalScopes() throws {
        let id = UUID().uuidString
        let sync = LearningSync(studentID: id)
        let local = LearningSessionStore<String>(service: "zhihuishu.renewal", studentID: id)
        let cloud = LearningSessionStore<String>(service: "zhihuishu.credentials", studentID: id)
        defer {
            try? sync.setEnabled(false)
            try? sync.removeCloudItems()
            _ = local.deleteSnapshot()
        }
        try local.save("legacy-local")
        try sync.removeLegacyZhihuishuLocalPassword()
        #expect(try local.snapshot() == nil)
        try sync.setEnabled(true)
        try cloud.save("legacy-cloud")
        try sync.setEnabled(false)
        try sync.removeLegacyZhihuishuCloudPasswordIfEnabled()
        try sync.setEnabled(true)
        #expect(try cloud.snapshot() == "legacy-cloud")
        try sync.removeLegacyZhihuishuCloudPasswordIfEnabled()
        #expect(try cloud.snapshot() == nil)
    }

    @Test func optInMigrationIsolationAndRemoval() throws {
        let id = UUID().uuidString
        let sync = LearningSync(studentID: id)
        let other = LearningSync(studentID: UUID().uuidString)
        let store = LearningSessionStore<WeLearnSessionSnapshot>(service: "welearn", studentID: id)
        let local = try JSONDecoder().decode(WeLearnSessionSnapshot.self, from: Data(#"{"account":"demo","cookies":[]}"#.utf8))
        let updated = try JSONDecoder().decode(WeLearnSessionSnapshot.self, from: Data(#"{"account":"other","cookies":[]}"#.utf8))
        defer {
            try? sync.setEnabled(false)
            try? sync.removeCloudItems()
            _ = store.deleteSnapshot()
        }
        #expect(!sync.enabled)
        try store.save(local)
        try sync.setEnabled(true, campusPassword: "example")
        #expect(try store.snapshot() == local)
        #expect(try sync.credential(.chaoxing)?.account == id)
        try sync.save(.welearn, account: "demo", password: "example2")
        #expect(try sync.credential(.welearn)?.account == "demo")
        #expect(try other.credential(.welearn) == nil)
        try store.save(updated)
        try sync.setEnabled(false)
        #expect(try store.snapshot() == updated)
        #expect(try sync.credential(.welearn) == nil)
        try sync.removeCloudItems()
        try sync.setEnabled(true)
        #expect(try sync.credential(.welearn) == nil)
        #expect(try sync.credential(.chaoxing) == nil)
    }

    @Test func neverUploadsRenewalForDifferentSyncedAccount() throws {
        let id = UUID().uuidString
        let sync = LearningSync(studentID: id)
        let store = EducgSessionStore(studentID: id)
        defer {
            try? sync.setEnabled(false)
            try? sync.removeCloudItems()
            try? store.remove()
        }
        try sync.setEnabled(true)
        try store.save(JSONDecoder().decode(EducgSessionSnapshot.self,
            from: Data(#"{"account":"cloud","cookies":[]}"#.utf8)))
        try sync.setEnabled(false)
        try store.setRenewal(account: "device", password: "example")
        try sync.setEnabled(true)
        #expect(try store.read()?.account == "cloud")
        #expect(try store.renewalCredential() == nil)
    }

    @Test func schoolGrantArrivesAfterStartupAndLogoutWinsOverStaleSession() async throws {
        let id = UUID().uuidString
        let sync = LearningSync(studentID: id)
        let session = ZhihuishuSession(studentID: id)
        let grant = SchoolLearningAccess(platform: .zhihuishu, studentID: id)
        let store = ZhihuishuStore(studentID: id)
        defer {
            session.close()
            try? sync.setEnabled(false)
            try? sync.removeCloudItems()
            _ = store.deleteSnapshot()
            grant.allowsAutomaticLogin = false
        }
        try sync.setEnabled(true)
        var attempts = 0
        session.prepareLogin { attempts += 1; return nil }
        while session.loading { await Task.yield() }
        #expect(attempts == 0)
        try grant.setPermission(true)
        session.reloadSyncedLogin()
        while session.loading { await Task.yield() }
        #expect(attempts == 1)
        try grant.setPermission(false)
        try store.save(JSONDecoder().decode(ZhihuishuSessionSnapshot.self,
            from: Data(#"{"studentID":"\#(id)","cookies":[]}"#.utf8)))
        session.reloadSyncedLogin()
        #expect(!session.loading && !session.isSignedIn)
        #expect(try store.snapshot() != nil)
        #expect(attempts == 1)
    }

    @Test func synchronizedSignOutRemovesPasswordWithoutAffectingOtherAccounts() throws {
        let sync = LearningSync(studentID: UUID().uuidString)
        let other = LearningSync(studentID: UUID().uuidString)
        defer {
            for item in [sync, other] {
                try? item.setEnabled(false)
                try? item.removeCloudItems()
                try? item.clearDeviceLogin(.pta)
            }
        }
        for item in [sync, other] {
            try item.setEnabled(true)
            try item.setRenewalLogin(.pta, account: "demo", password: "example")
        }
        PTASession(studentID: sync.studentID).signOut()
        #expect(try sync.renewalLogin(.pta) == nil)
        #expect(try other.renewalLogin(.pta)?.account == "demo")
    }

    @Test func schoolSessionExpiryAndLogoutPreserveOtherPlatformCredentials() async throws {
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
        store.allowsAutomaticLogin = true
        try sync.save(.welearn, account: "example", password: "other")
        let expired = try JSONDecoder().decode(ZhihuishuSessionSnapshot.self,
            from: Data("{\"studentID\":\"\(id)\",\"cookies\":[]}".utf8))
        try store.save(expired)
        #expect(try store.matches(expired))
        session.refresh()
        while session.loading { await Task.yield() }
        #expect(session.needsLogin)
        #expect(try store.snapshot() == nil)
        #expect(store.allowsAutomaticLogin)
        session.signOut()
        #expect(!store.allowsAutomaticLogin)
        #expect(try sync.credential(.welearn)?.account == "example")
    }

    @Test func weLearnExpiryUsesSameAccountOnceAndStopsForVerification() async throws {
        let id = UUID().uuidString
        let sync = LearningSync(studentID: id)
        let store = LearningSessionStore<WeLearnSessionSnapshot>(service: "welearn", studentID: id)
        var calls = 0
        let session = WeLearnSession(studentID: id) { candidate, password in
            #expect(candidate.account == "example")
            #expect(password == "local-password")
            calls += 1
            return .smsRequired
        }
        defer { session.signOut(); session.close() }
        try sync.setRenewalLogin(.welearn, account: "example", password: "local-password")
        try store.save(JSONDecoder().decode(WeLearnSessionSnapshot.self,
            from: Data(#"{"account":"example","cookies":[]}"#.utf8)))
        session.refresh()
        session.refresh()
        while session.loading { await Task.yield() }
        #expect(calls == 1)
        #expect(session.needsLogin && session.expired)
        #expect(try store.snapshot() == nil)
        session.signOut()
        #expect(try sync.renewalLogin(.welearn) == nil)
    }

    @Test func weLearnSkipsAppleMismatchedOrDisabledPasswordLogin() async throws {
        for account in ["", "another", "example"] {
            let id = UUID().uuidString
            let sync = LearningSync(studentID: id)
            let store = LearningSessionStore<WeLearnSessionSnapshot>(service: "welearn", studentID: id)
            let session = WeLearnSession(studentID: id) { _, _ in
                Issue.record("Unexpected password login")
                return .smsRequired
            }
            defer { session.signOut(); session.close() }
            sync.allowsWeLearnRenewal = account != "example"
            try sync.setRenewalLogin(.welearn, account: "example", password: "local-password")
            try store.save(JSONDecoder().decode(WeLearnSessionSnapshot.self,
                from: Data(#"{"account":"\#(account)","cookies":[]}"#.utf8)))
            session.refresh()
            while session.loading { await Task.yield() }
            #expect(session.needsLogin)
        }
    }

    @Test func educgRenewalSurvivesSyncAndRequiresMatchingAccount() throws {
        let id = UUID().uuidString
        let store = EducgSessionStore(studentID: id)
        let sync = LearningSync(studentID: id)
        defer {
            try? sync.setEnabled(false)
            try? sync.removeCloudItems()
            try? store.remove()
        }
        try store.setRenewal(account: "a", password: "example")
        #expect(try store.renewalPassword(for: "b") == nil)
        #expect(try EducgSessionStore(studentID: UUID().uuidString).renewalPassword(for: "a") == nil)
        try sync.setEnabled(true)
        #expect(try store.renewalPassword(for: "a") == "example")
        try sync.setEnabled(false)
        try sync.removeCloudItems()
        #expect(try store.renewalPassword(for: "a") == "example")
        try store.remove()
        #expect(try store.renewalPassword(for: "a") == nil)
    }

    @Test func educgColdStartWithoutSnapshotUsesLocalLoginOnce() async throws {
        let id = UUID().uuidString
        let store = EducgSessionStore(studentID: id)
        try store.setRenewal(account: "independent", password: "local-password")
        var attempts = 0
        let session = EducgSession(studentID: id) { account, password in
            #expect(account == "independent")
            #expect(password == "local-password")
            attempts += 1
            throw URLError(.notConnectedToInternet)
        }
        defer { session.close(); try? store.remove() }
        #expect(try store.read() == nil)
        session.prepareLogin()
        session.prepareLogin()
        while session.loading { await Task.yield() }
        #expect(attempts == 1)
        #expect(session.failure != nil)
        #expect(try store.renewalPassword(for: "independent") == "local-password")
        session.resumeLogin()
        session.resumeLogin()
        while session.loading { await Task.yield() }
        #expect(attempts == 2)
        session.signOut()
        #expect(try store.renewalCredential() == nil)
        session.prepareLogin()
        while session.loading { await Task.yield() }
        #expect(attempts == 2)
    }

    @Test func educgSignOutCancelsMissingSnapshotRecovery() async throws {
        let id = UUID().uuidString
        let store = EducgSessionStore(studentID: id)
        try store.setRenewal(account: "a", password: "example")
        let session = EducgSession(studentID: id) { _, _ in
            Issue.record("A cancelled startup must not submit credentials")
            throw EducgLoginError.rejected
        }
        defer { session.close(); try? store.remove() }
        session.prepareLogin()
        #expect(session.loading)
        session.signOut()
        await Task.yield()
        #expect(!session.connected && !session.loading)
        #expect(try store.renewalCredential() == nil)
    }

    @Test(arguments: [0, 1, 2])
    func educgRenewalFailurePreservesCredentials(_ challenge: Int) async throws {
        let id = UUID().uuidString
        let store = EducgSessionStore(studentID: id)
        let snapshot = try JSONDecoder().decode(EducgSessionSnapshot.self,
            from: Data(#"{"account":"a","cookies":[]}"#.utf8))
        try store.save(snapshot)
        try store.setRenewal(account: "a", password: "example")
        var attempts = 0
        let session = EducgSession(studentID: id) { account, password in
            #expect(account == "a")
            #expect(password == "example")
            attempts += 1
            if attempts == 1 { throw URLError(.notConnectedToInternet) }
            switch challenge {
            case 0: throw EducgCaptchaRecognitionError.invalidImage
            case 1: throw WUSTOperation.educgLogin.failure(for: EducgLoginError.expired)
            default: throw EducgLoginError.rejected
            }
        }
        defer { session.close(); try? store.remove() }
        session.prepareLogin()
        while session.loading { await Task.yield() }
        #expect(attempts == 1)
        #expect(session.failure != nil)
        #expect(try store.matches(snapshot))
        await session.refresh(force: true)
        #expect(attempts == 2)
        #expect(session.expired)
        #expect(session.failure != nil)
        #expect(try store.matches(snapshot))
        #expect(try store.renewalPassword(for: "a") == "example")
        session.signOut()
        #expect(try store.read() == nil)
        #expect(try store.renewalPassword(for: "a") == nil)
    }

    @Test func legacySyncRequiresEducgOptIn() throws {
        let id = UUID().uuidString
        let sync = LearningSync(studentID: id)
        let store = EducgSessionStore(studentID: id)
        let key = "learning.keychain.v1." + SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        defer {
            try? sync.setEnabled(false)
            try? sync.removeCloudItems()
            try? store.remove()
            UserDefaults.standard.removeObject(forKey: key)
            UserDefaults.standard.removeObject(forKey: key + ".educg")
        }
        let local = try JSONDecoder().decode(EducgSessionSnapshot.self,
            from: Data(#"{"account":"local","cookies":[]}"#.utf8))
        try store.save(local)
        UserDefaults.standard.set(true, forKey: key)
        #expect(sync.enabled && !sync.syncsEducg)
        try sync.setEnabled(false)
        #expect(try store.matches(local))
        UserDefaults.standard.set(true, forKey: key)
        try sync.includeEducg()
        #expect(sync.syncsEducg)
        #expect(try store.matches(local))
    }

    @Test func educgStaleRestoreCannotDeleteReplacement() throws {
        let id = UUID().uuidString
        let sync = LearningSync(studentID: id)
        let store = EducgSessionStore(studentID: id)
        let session = EducgSession(studentID: id)
        defer {
            session.close()
            try? sync.setEnabled(false)
            try? sync.removeCloudItems()
            try? store.remove()
        }
        try sync.setEnabled(true)
        try store.save(JSONDecoder().decode(EducgSessionSnapshot.self,
            from: Data(#"{"account":"old","cookies":[]}"#.utf8)))
        session.prepareLogin()
        #expect(session.connected)
        let replacement = try JSONDecoder().decode(EducgSessionSnapshot.self,
            from: Data(#"{"account":"new","cookies":[]}"#.utf8))
        try store.save(replacement)
        session.signOut()
        #expect(try store.matches(replacement))
        session.signOut()
        #expect(try store.read() == nil)
        #expect(!session.connected)
    }

    @Test func educgMigrationConflictAndDeletion() throws {
        let id = UUID().uuidString
        let sync = LearningSync(studentID: id)
        let store = EducgSessionStore(studentID: id)
        func snapshot(_ account: String) throws -> EducgSessionSnapshot {
            try JSONDecoder().decode(EducgSessionSnapshot.self,
                from: Data(#"{"account":"\#(account)","cookies":[]}"#.utf8))
        }
        defer {
            try? sync.setEnabled(false)
            try? sync.removeCloudItems()
            try? store.remove()
        }
        #expect(!sync.syncsEducg)
        let original = try snapshot("original")
        try store.save(original)
        try sync.setEnabled(true)
        #expect(sync.syncsEducg)
        #expect(try store.matches(original))
        #expect(try EducgSessionStore(studentID: UUID().uuidString).read() == nil)
        try store.save(snapshot("synced"))
        try sync.setEnabled(false)
        #expect(try store.read()?.account == "synced")
        try store.save(original)
        try sync.setEnabled(true)
        #expect(try !store.matches(original))
        #expect(try store.read()?.account == "synced")
        try sync.setEnabled(false)
        try sync.removeCloudItems()
        #expect(try store.read()?.account == "synced")
        try store.remove()
        try sync.setEnabled(true)
        #expect(try store.read() == nil)
        try store.save(original)
        try store.remove()
        try sync.setEnabled(false)
        #expect(try store.read() == nil)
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
