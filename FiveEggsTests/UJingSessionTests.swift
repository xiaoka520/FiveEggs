import CryptoKit
import Foundation
import Testing
@testable import WUSTFoundation
@testable import FiveEggs

@MainActor
struct UJingSessionTests {
    @Test func lostResponseAndParallelCheckoutNeverReplayPayment() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = LaundrySession(studentID: suite, defaults: defaults)
        let fixture = Data(#"{"userID":"one","firstVerifiedAt":1,"lastVerifiedAt":1,"token":"fixture"}"#.utf8)
        try first.signIn(JSONDecoder().decode(LaundryCredential.self, from: fixture))
        let second = LaundrySession(studentID: suite, defaults: defaults)
        second.restore()
        let slot = try first.attempt(.washer, resource: "A")
        defer { if let record = try? slot.read() { try? slot.resolve(record) } }
        var calls = 0
        let started = AsyncStream<Void>.makeStream()
        let gate = AsyncStream<Void>.makeStream()
        let work = Task {
            try await first.createWasherCheckout(goodsID: "A", skuID: "1") { _ in
                calls += 1
                started.continuation.finish()
                for await _ in gate.stream {}
                return "order"
            }
        }
        for await _ in started.stream {}
        try await second.createWasherCheckout(goodsID: "A", skuID: "2") { _ in
            Issue.record("Duplicate order from another window")
            return "duplicate"
        }
        gate.continuation.finish()
        try await work.value
        #expect(calls == 1)
        let submitted = try #require(try slot.read())
        #expect(submitted.order == "order")
        first.recordWasherPayment(orderID: "order", status: 3)
        first.recordWasherPayment(orderID: "order", status: 2)
        #expect(try slot.read()?.status == 3)
        let claim = try first.claimCashier("order")
        #expect(throws: DeviceAttempt.Failure.pending) { try first.claimCashier("order") }
        first.endCashier("order", claim: UUID())
        #expect(throws: DeviceAttempt.Failure.pending) { try first.claimCashier("order") }
        first.endCashier("order", claim: claim)
        let lost = try first.attempt(.washer, resource: "B")
        defer { if let record = try? lost.read() { try? lost.resolve(record) } }
        await #expect(throws: URLError(.timedOut)) {
            try await first.createWasherCheckout(goodsID: "B", skuID: "2") { _ in
                calls += 1
                throw URLError(.timedOut)
            }
        }
        first.close()
        let reopened = LaundrySession(studentID: suite, defaults: defaults)
        reopened.restore()
        try await reopened.createWasherCheckout(goodsID: "B", skuID: "2") { _ in
            calls += 1
            return "duplicate"
        }
        #expect(calls == 2)
        #expect(try lost.read() != nil)
        guard case .awaitingOrder = reopened.washerCheckout(for: "B") else {
            Issue.record("Missing unknown result")
            return
        }
    }

    @Test func walletAndSettlementCannotBeReleasedByTimer() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let scope = LaundryAccountStorage(studentID: suite, defaults: defaults)
        for kind in [DeviceAttempt.Kind.wallet, .settlement] {
            let slot = try DeviceAttempt(storage: scope, owner: "fixture", kind: kind, resource: "order")
            let record = try slot.begin()
            slot.finishRequest(record)
            defer { try? slot.resolve(record) }
            #expect(!record.mayReview)
            #expect(throws: DeviceAttempt.Failure.changed) { try slot.releaseAfterReview(record) }
            #expect(throws: DeviceAttempt.Failure.pending) { try slot.begin() }
        }
    }

    @Test func pendingOperationsSurviveRestartAndRejectLateRelease() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LaundryAccountStorage(studentID: suite, defaults: defaults)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for kind in [DeviceAttempt.Kind.washer, .smartOrder, .shower, .drinking, .bluetooth, .dispenser] {
            let slot = try DeviceAttempt(storage: store, owner: "one", kind: kind, resource: "A")
            let first = try slot.begin(mode: "test", now: now)
            defer { slot.finishRequest(first); try? slot.resolve(first) }
            let reopened = try DeviceAttempt(storage: store, owner: "one", kind: kind, resource: "A")
            #expect(try reopened.read() == first)
            #expect(throws: DeviceAttempt.Failure.pending) { try reopened.begin() }
            #expect(first.mayReview)
            #expect(throws: DeviceAttempt.Failure.changed) { try reopened.releaseAfterReview(first) }
            slot.finishRequest(first)
            #expect(try DeviceAttempt(storage: store, owner: "two", kind: kind, resource: "A").read() == nil)
            #expect(try DeviceAttempt(storage: store, owner: "one", kind: kind, resource: "B").read() == nil)
            try reopened.releaseAfterReview(first)
            #expect(try slot.read() == nil)
            let next = try slot.begin()
            defer { slot.finishRequest(next); try? slot.resolve(next) }
            #expect(throws: DeviceAttempt.Failure.changed) { try reopened.resolve(first) }
            try slot.attach("verified", to: next, status: 3)
            try slot.attach("verified", to: next, status: 2)
            #expect(try slot.read()?.status == 3)
            #expect(throws: DeviceAttempt.Failure.changed) { try reopened.releaseAfterReview(next) }
        }
    }

    #if os(iOS)
    @Test func pendingDispenserIsScopedAndRestored() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = LaundrySession(studentID: suite, defaults: defaults)
        let token = try UtilityCredential(token: UUID().uuidString)
        try first.setLife798Credential(token)
        let slot = try first.dispenserSlot(token)
        let record = try slot.begin(mode: "001234567890123")
        slot.finishRequest(record)
        defer { try? slot.resolve(record) }
        first.close()
        let second = LaundrySession(studentID: suite, defaults: defaults)
        second.restore()
        #expect(second.life798Pending?.id == record.mode)
        try second.setLife798Credential(UtilityCredential(token: UUID().uuidString))
        #expect(second.life798Pending == nil)
        try second.setLife798Credential(token)
        #expect(second.dispenserRecord == record)
        try slot.resolve(record)
        second.restoreDispenser()
        #expect(second.life798Pending == nil)
    }
    #endif

    @Test func historyReusesPreview() async throws {
        var pages: [Int] = []
        let version = Date.now
        func fetch(_ page: Int, _ size: Int) async throws -> [SmartLaundryOrder] {
            pages.append(page)
            return (0..<(page == 1 ? size : 1)).map { index in
                SmartLaundryOrder(id: "\(page)-\(index)", storeName: nil, deviceID: nil, deviceNo: nil,
                                  deviceTypeName: nil, status: nil, statusRemark: nil, createdAt: nil,
                                  isPaused: nil, remainingSeconds: nil, observedAt: version)
            }
        }
        let first = try await OrderHistoryPage.load(1, version: version, candidate: nil, fetch: fetch)
        let next = try #require(first.next)
        let second = try await OrderHistoryPage.load(2, version: version, candidate: next, fetch: fetch)
        #expect(second.orders.map(\.id) == ["2-0"])
        #expect(pages == [1, 2])
        _ = try await CampusSession.$isManualRefresh.withValue(true) {
            try await OrderHistoryPage.load(2, version: version, candidate: next, fetch: fetch)
        }
        _ = try await OrderHistoryPage.load(2, version: version.addingTimeInterval(1), candidate: next, fetch: fetch)
        #expect(pages == [1, 2, 2, 2])
    }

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
        #expect(SmartLaundryOrder.isActivity("ujing:123:456"))
        #expect(!SmartLaundryOrder.isActivity("456"))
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
        try session.setUJingCredential(SmartLaundryCredential(token: token))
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
        try a.setUJingCredential(SmartLaundryCredential(token: "first"))
        a.preferences.select(.init(id: "shop-a", name: "shop", page: 1))
        a.ujingPreferences.recordWasher(id: "washer", storeName: "shop", deviceNo: "1")
        a.rememberProvider(.ujing)
        #expect(b.lastProvider == .pangguai)
        #if os(iOS)
        try a.setLife798Credential(UtilityCredential(token: "water-a"))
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
        try b.setUJingCredential(SmartLaundryCredential(token: "second"))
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
        #expect(reopened.life798Credential == (try UtilityCredential(token: "water-a")))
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
        let original = try SmartLaundryCredential(token: "fixture")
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
        for error in [SmartLaundryError.rejected(1614), SmartLaundryError.http(500), failure, CancellationError()] as [Error] {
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
        let credential = try SmartLaundryCredential(token: "fixture")
        try session.setUJingCredential(credential)
        let old = session.ujingModifiedAt
        session.rememberUJingRooms([], isNearby: true, version: old)
        #expect(session.lastUJingRooms?.isNearby == true)
        do {
            try await session.authorizedUJing("runningOrders") { _ in
                try session.setUJingCredential(credential)
                throw SmartLaundryError.loginRequired
            }
        } catch SmartLaundryError.loginRequired {}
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
            try await session.authorizedUJing("runningOrders") { _ in throw SmartLaundryError.loginRequired }
        } catch SmartLaundryError.loginRequired {}
        #expect(session.ujingCredential == nil)
        #expect(changes == 3)
    }

    @Test func cloudRoundTrip() async throws {
        let token = UUID().uuidString
        let credential = try SmartLaundryCredential(token: token)
        let key = SymmetricKey(size: .bits256)
        let version = try await CloudPayloadCrypto.localLaundry(
            credential, credentialModifiedAt: .now, preferences: nil,
            preferencesModifiedAt: .distantPast, key: key, keyID: UUID())
        let cloud = try #require(version).value
        #expect(try JSONEncoder().encode(cloud).range(of: Data(token.utf8)) == nil)
        let restored = try await CloudPayloadCrypto.openLaundry(cloud, key: key, as: SmartLaundryCredential.self)
        #expect(try JSONEncoder().encode(restored) == JSONEncoder().encode(credential))
        await #expect(throws: (any Error).self) {
            _ = try await CloudPayloadCrypto.openLaundry(cloud, key: key)
        }
    }
}
