import CryptoKit
import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct UJingSessionTests {
    @Test func onlySignedInProviderTakesPriorityOtherwiseRestoreLastPage() {
        for last in [LaundryPreferences.Provider.pangguai, .ujing] {
            #expect(last.preferred(pangguaiSignedIn: true, ujingSignedIn: false) == .pangguai)
            #expect(last.preferred(pangguaiSignedIn: false, ujingSignedIn: true) == .ujing)
            #expect(last.preferred(pangguaiSignedIn: true, ujingSignedIn: true) == last)
            #expect(last.preferred(pangguaiSignedIn: false, ujingSignedIn: false) == last)
        }
    }

    @Test func buildingAndFollowedFloorsMigrateAndSyncSeparately() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = WUSTAccount(studentID: suite)
        account.lastLoginAt = .now
        LaundryAccountStorage.reserveLegacyOwner([account], in: defaults)
        let storage = LaundryAccountStorage(studentID: suite, defaults: defaults)
        defaults.set("floor-1", forKey: "laundry.ujing.preferredStoreID")
        let local = LaundryPreferences(storage: storage, provider: .ujing)
        #expect(local.shop?.id == "floor-1")
        let selection = LaundryShopSelection(id: "floor-1", name: "南一", coordinate: nil, page: 2,
                                             machineCount: 8, useCampus: true)
        local.select(selection)
        let floor = LaundryMachineRef(id: "floor-3", name: "南一-3楼")
        local.toggleFollow(floor)
        let remote = LaundryPreferences(storage: storage, provider: .ujing)
        #expect(remote.followedMachines == [floor])
        #expect(LaundryPreferences(storage: storage).shop == nil)
        let data = try #require(local.snapshot)
        remote.unfollowAll()
        remote.applyCloud(data, modifiedAt: .distantPast)
        #expect(remote.followedMachines.isEmpty)
        remote.applyCloud(data, modifiedAt: remote.modifiedAt.addingTimeInterval(1))
        #expect(remote.shop == selection)
        #expect(remote.followedMachines == [floor])
        #expect(UJingOrder.isActivity("ujing:123:456"))
        #expect(!UJingOrder.isActivity("456"))
    }

    @Test func savedDevicesPersistAcrossBuildingsAndCloudUpdates() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let storage = LaundryAccountStorage(studentID: suite, defaults: defaults)
        let local = LaundryPreferences(storage: storage, provider: .ujing)
        local.select(.init(id: "one", name: "南一", page: 1))
        let old = try #require(local.snapshot)
        var washer = UJingSavedWasher(id: "a", storeName: "南一-1楼", deviceNo: "1")
        local.recordWasher(id: "a", storeName: "南一-1楼", deviceNo: "1")
        #expect(local.savedWashers == [washer])
        washer.note = " 靠窗 "
        local.saveWasher(washer)
        washer.note = "靠窗"
        let edited = local.modifiedAt
        local.recordWasher(id: "a", storeName: "南一-1楼", deviceNo: "1")
        #expect(local.modifiedAt == edited)
        #expect(local.savedWashers == [washer])
        local.select(.init(id: "two", name: "南二", page: 1))
        let other = UJingSavedWasher(id: "b", storeName: "南二-1楼", deviceNo: "1")
        local.saveWasher(other)
        let restored = LaundryPreferences(storage: storage, provider: .ujing)
        #expect(restored.savedWashers == [washer, other])
        #expect(LaundryPreferences(storage: storage).savedWashers.isEmpty)
        let saved = try #require(local.snapshot)
        local.removeWasher(id: "a")
        #expect(local.savedWashers == [other])
        restored.applyCloud(try #require(local.snapshot), modifiedAt: local.modifiedAt.addingTimeInterval(1))
        #expect(restored.savedWashers == [other])
        restored.applyCloud(old, modifiedAt: restored.modifiedAt.addingTimeInterval(1))
        #expect(restored.savedWashers.isEmpty)
        restored.applyCloud(saved, modifiedAt: restored.modifiedAt.addingTimeInterval(1))
        #expect(restored.savedWashers == [washer, other])
    }

    @Test func encryptedRestoreAndIndependentSignOut() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var changes = 0
        let session = LaundrySession(studentID: suite, defaults: defaults) { changes += 1 }
        let fixture = Data(#"{"userID":"other","firstVerifiedAt":1,"lastVerifiedAt":1,"token":"fixture"}"#.utf8)
        try session.signIn(JSONDecoder().decode(LaundryCredential.self, from: fixture))
        let token = UUID().uuidString
        try session.setUJingCredential(UJingCredential(token: token))
        let saved = try #require(defaults.data(forKey: session.storage.key("ujingCredentialState.v1")))
        #expect(saved.range(of: Data(token.utf8)) == nil)
        let restored = LaundrySession(studentID: suite, defaults: defaults) { changes += 1 }
        restored.restore()
        #expect(restored.ujingCredential != nil)
        #expect(restored.ujingModifiedAt == session.ujingModifiedAt)
        #expect(restored.credential?.userID == "other")
        try restored.setUJingCredential(nil)
        session.restore()
        #expect(session.ujingCredential == nil)
        #expect(session.credential?.userID == "other")
        #expect(changes == 3)
    }

    #if DEBUG
    @Test func switchingStudentsKeepsIndependentDeviceAccountsAndDropsLateResults() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = LaundrySession(studentID: "student-a", defaults: defaults)
        let b = LaundrySession(studentID: "student-b", defaults: defaults)
        let fixture = Data(#"{"userID":"fixture","firstVerifiedAt":1,"lastVerifiedAt":1,"token":"fixture"}"#.utf8)
        try a.signIn(JSONDecoder().decode(LaundryCredential.self, from: fixture))
        try a.setUJingCredential(UJingCredential(token: "first"))
        a.preferences.select(.init(id: "shop-a", name: "shop", page: 1))
        a.ujingPreferences.recordWasher(id: "washer", storeName: "shop", deviceNo: "1")
        a.rememberProvider(.ujing)
        #expect(b.lastProvider == .pangguai)
        #if os(iOS)
        try a.setLife798Credential(Life798Credential(token: "water-a"))
        #expect(!b.storage.ownsActivity(a.storage.activityOwnerID))
        #endif
        b.restore()
        #expect(b.credential == nil && b.ujingCredential == nil)
        #expect(b.preferences.shop == nil && b.ujingPreferences.savedWashers.isEmpty)
        #if os(iOS)
        #expect(b.life798Credential == nil)
        #endif
        // Moving encrypted bytes to a different key must not transfer the login.
        let key = "ujingCredentialState.v1"
        defaults.set(defaults.data(forKey: a.storage.key(key)), forKey: b.storage.key(key))
        b.restore()
        #expect(b.ujingCredential == nil)
        try b.setUJingCredential(UJingCredential(token: "second"))
        await #expect(throws: CancellationError.self) {
            try await a.authorizedUJing("fixture") { _ in
                a.close()
                return "late"
            }
        }
        #expect(throws: CancellationError.self) { try a.setUJingCredential(nil) }
        a.restore()
        #expect(a.credential == nil && a.ujingCredential == nil)
        a.ujingPreferences.removeWasher(id: "washer")
        let reopened = LaundrySession(studentID: "student-a", defaults: defaults)
        reopened.restore()
        #expect(reopened.credential?.userID == "fixture")
        #expect(reopened.ujingCredential != nil && reopened.ujingModifiedAt == a.ujingModifiedAt)
        #expect(reopened.preferences.shop?.id == "shop-a")
        #expect(reopened.ujingPreferences.savedWashers.count == 1)
        #expect(reopened.lastProvider == .ujing)
        #if os(iOS)
        #expect(reopened.life798Credential == (try Life798Credential(token: "water-a")))
        #expect(reopened.storage.ownsActivity(a.storage.activityOwnerID))
        #endif
    }

    @Test(arguments: [false, true])
    func legacyStateOnlyMigratesToAnUnambiguousAccount(ambiguous: Bool) throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = "student-a"
        let a = WUSTAccount(studentID: id)
        let b = WUSTAccount(studentID: "student-b")
        a.lastLoginAt = .now
        b.lastLoginAt = .distantPast
        let original = try UJingCredential(token: "fixture")
        let cipher = try AccountDataVault.seal(JSONEncoder().encode(original),
                                               authenticating: Data("fiveeggs.ujing.credential".utf8))
        struct Legacy: Codable { let ciphertext: Data; let modifiedAt: Date }
        let key = "ujingCredentialState.v1"
        let date = Date(timeIntervalSinceReferenceDate: 200)
        try defaults.set(JSONEncoder().encode(Legacy(ciphertext: cipher, modifiedAt: date)), forKey: key)
        defaults.set("floor-1", forKey: "laundry.ujing.preferredStoreID")
        LaundryAccountStorage.reserveLegacyOwner(ambiguous ? [a, b] : [a], in: defaults)
        LaundryAccountStorage.reserveLegacyOwner([b], in: defaults)
        let other = LaundrySession(studentID: b.studentID, defaults: defaults)
        other.restore()
        #expect(other.ujingCredential == nil && other.ujingPreferences.shop == nil)
        let owner = LaundrySession(studentID: id, defaults: defaults)
        owner.restore()
        #expect((owner.ujingCredential != nil) == !ambiguous)
        #expect((owner.ujingPreferences.shop?.id == "floor-1") == !ambiguous)
        #expect((defaults.data(forKey: key) != nil) == ambiguous)
        if !ambiguous {
            #expect(owner.ujingModifiedAt == date)
            try owner.setUJingCredential(nil)
            owner.restore()
            #expect(owner.ujingCredential == nil)
        }
    }

    @Test func diagnosticCodesWithoutPayloads() async throws {
        let secret = UUID().uuidString
        let failure = NSError(domain: secret, code: 42, userInfo: [NSLocalizedDescriptionKey: secret])
        for error in [UJingError.rejected(1614), UJingError.http(500), failure, CancellationError()] as [Error] {
            do {
                try await LaundryDiagnostics.ujingRequest("testQuery") { throw error }
            } catch {}
        }
        for log in [LaundryDiagnostics.entries, AppDebug.entries] {
            let lines = log.filter { $0.contains("ujing.testQuery") }.joined(separator: "\n")
            #expect(lines.contains("serviceCode=1614"))
            #expect(lines.contains("HTTP=500"))
            #expect(lines.contains("cancelled"))
            #expect(!lines.contains(secret))
        }
    }
    #endif

    @Test func staleRequestsAndCloudSignOut() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var changes = 0
        let session = LaundrySession(studentID: suite, defaults: defaults) { changes += 1 }
        let credential = try UJingCredential(token: "fixture")
        try session.setUJingCredential(credential)
        let old = session.ujingModifiedAt
        session.rememberUJingRooms([], isNearby: true, version: old)
        #expect(session.lastUJingRooms?.isNearby == true)
        do {
            try await session.authorizedUJing("runningOrders") { _ in
                try session.setUJingCredential(credential)
                throw UJingError.loginRequired
            }
        } catch UJingError.loginRequired {}
        session.rememberUJingRooms([], isNearby: false, version: old)
        #expect(session.lastUJingRooms == nil)
        try session.applyCloudUJing(nil, modifiedAt: old)
        #expect(session.ujingCredential != nil)
        let current = session.ujingModifiedAt
        session.rememberUJingRooms([], isNearby: false, version: current)
        try session.applyCloudUJing(nil, modifiedAt: current)
        #expect(session.lastUJingRooms == nil)
        try session.applyCloudUJing(credential, modifiedAt: current)
        #expect(session.ujingCredential == nil)
        try session.applyCloudUJing(credential, modifiedAt: current.addingTimeInterval(1))
        #expect(session.ujingCredential != nil)
        #expect(changes == 2)
        do {
            try await session.authorizedUJing("runningOrders") { _ in throw UJingError.loginRequired }
        } catch UJingError.loginRequired {}
        #expect(session.ujingCredential == nil)
        #expect(changes == 3)
    }

    @Test func cloudRoundTrip() async throws {
        let token = UUID().uuidString
        let credential = try UJingCredential(token: token)
        let key = SymmetricKey(size: .bits256)
        let version = try await CloudPayloadCrypto.localLaundry(
            credential, credentialModifiedAt: .now, preferences: nil,
            preferencesModifiedAt: .distantPast, key: key, keyID: UUID())
        let cloud = try #require(version).value
        #expect(try JSONEncoder().encode(cloud).range(of: Data(token.utf8)) == nil)
        let restored = try await CloudPayloadCrypto.openLaundry(cloud, key: key, as: UJingCredential.self)
        #expect(try JSONEncoder().encode(restored) == JSONEncoder().encode(credential))
        await #expect(throws: (any Error).self) {
            _ = try await CloudPayloadCrypto.openLaundry(cloud, key: key)
        }
    }
}
