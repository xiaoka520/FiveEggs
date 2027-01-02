import Foundation
import SwiftData
import Synchronization
import Testing
@testable import FiveEggs
@testable import WUSTFoundation

@MainActor
struct CampusCardReuseTests {
    @Test func watchMetersFollowPhoneOrderAndRemoval() throws {
        func bookmark(_ room: String) throws -> CampusElectricityLocation.Bookmark {
            try JSONDecoder().decode(CampusElectricityLocation.Bookmark.self, from:
                Data(#"{"address":"same","fields":{"room":"\#(room)"}}"#.utf8))
        }
        let primary = try bookmark("primary")
        let additional = try bookmark("manual")
        var grant = WatchSnapshot.CardAccess(binding: Data(repeating: 1, count: 32), modifiedAt: .now)
        #expect(grant.meters.isEmpty)
        grant.setMeters([primary, additional])
        let copy = try JSONDecoder().decode(WatchSnapshot.CardAccess.self, from: JSONEncoder().encode(grant))
        #expect(copy.meters == [primary, additional])
        grant.setMeters([additional])
        #expect(grant.meters == [additional])
        grant.setMeters([])
        #expect(grant.meters.isEmpty)
        grant.meterBookmarks = Data([0])
        #expect(grant.meters.isEmpty)
    }

    @Test func migrateCampusCardKeychainWithoutMixingAccounts() throws {
        let id = UUID().uuidString
        let sync = CampusCardSync(studentID: id)
        let local = CampusCardCredential.item(for: id)
        let cloud = CampusCardCredential.item(for: id, cloud: true)
        defer {
            try? sync.clearDevice()
            try? cloud.remove()
        }
        let credential = CampusCardCredential(account: "fixture", password: "test-only",
                                               snapshot: .init(accessToken: "dummy", refreshToken: "dummy2"))
        let saved = try JSONEncoder().encode(credential)
        try local.write(saved)
        #expect(!sync.enabled)
        try sync.setEnabled(true)
        #expect(sync.active.cloud)
        #expect(try cloud.read() == saved)
        #expect(try local.read() == nil)
        try sync.setEnabled(false)
        #expect(!sync.active.cloud)
        let restored = try #require(try local.read())
        let tokens = try #require(try JSONDecoder().decode(CampusCardCredential.self, from: restored).snapshot)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(try encoder.encode(tokens) == encoder.encode(credential.snapshot))
        try local.write(JSONEncoder().encode(CampusCardCredential(account: "other", password: "test")))
        #expect(throws: CampusCardSync.SyncError.accountConflict) { try sync.setEnabled(true) }
        #expect(!sync.enabled)
        #expect(try cloud.read() == saved)
        try sync.deleteSyncedLogin()
        #expect(try cloud.read() == nil)
    }

    @Test func schoolLogoutKeepsCardUntilExplicitExitOrAccountSwitch() async throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: WUSTAccount.self, configurations: config)
        let context = container.mainContext
        let id = UUID().uuidString
        let profile = StudentProfile(studentID: id)
        let other = StudentProfile(studentID: UUID().uuidString)
        let login = CampusCardCredential.item(for: id)
        let meters = CampusMeterPreferences.item(for: id)
        let history = MeterHistory.item(for: id)
        let sync = CampusCardSync(studentID: id)
        defer { sync.explicitlySignedOut = false }
        let reminderID = "meter." + UUID().uuidString
        defer {
            try? login.remove()
            try? meters.remove()
            try? history.remove()
            UserDefaults.standard.removeObject(forKey: reminderID)
            UserDefaults.standard.removeObject(forKey: reminderID + ".fireDate")
        }
        func bookmark(_ room: String) throws -> CampusElectricityLocation.Bookmark {
            try JSONDecoder().decode(CampusElectricityLocation.Bookmark.self, from:
                Data(#"{"address":"\#(room)","fields":{"room":"\#(room)"}}"#.utf8))
        }
        let saved = try CampusMeterPreferences(account: id, primary: bookmark("default"),
                                               additional: bookmark("manual"), additionalModifiedAt: .now)
        let credentials = CampusCardCredential(account: id, password: "012345",
                                               snapshot: .init(accessToken: "valid", refreshToken: "refresh"))
        func seed() throws {
            try login.write(JSONEncoder().encode(credentials))
            try meters.write(JSONEncoder().encode(saved))
            let samples = [MeterSample(date: .now, quantity: 33, balance: 17)]
            let readings = [MeterHistory(account: id, meter: saved.primary, samples: samples, reminderID: reminderID),
                            MeterHistory(account: id, meter: try bookmark("manual"), samples: samples)]
            try history.write(PropertyListEncoder().encode(readings))
            UserDefaults.standard.set(true, forKey: reminderID)
            UserDefaults.standard.set(Date.distantFuture, forKey: reminderID + ".fireDate")
        }
        _ = try WUSTAccount.recordLogin(profile: profile, password: nil, allowPasswordless: true, in: context)
        try seed()
        try WUSTAccount.clearSignIn(studentID: id, in: context)
        CampusSession(studentID: id, context: context).close()
        _ = try WUSTAccount.recordLogin(profile: profile, password: nil, allowPasswordless: true, in: context)
        let transportConfig = URLSessionConfiguration.ephemeral
        transportConfig.protocolClasses = [CardReuseProtocol.self]
        let transport = URLSession(configuration: transportConfig)
        defer { transport.invalidateAndCancel() }
        let restored = CampusCardSession(studentID: id, resume: { CampusCardClient(snapshot: $0, session: transport) }) { _, _ in
            Issue.record("Unexpected password login")
            throw CampusCardError.loginFailed
        }
        restored.open()
        #expect(restored.signedIn)
        #expect(restored.summary.meters.map(\.address) == ["default", "manual"])
        let histories = try MeterHistory.read(id)
        #expect(histories.map(\.meter.address) == ["default", "manual"])
        #expect(histories.first?.samples.first?.quantity == 33)
        #expect(histories.last?.samples.first?.balance == 17)
        #expect(histories.first?.reminder?.enabled == true)
        #expect(UserDefaults.standard.object(forKey: reminderID + ".fireDate") == nil)
        restored.signOut()
        #expect(try login.read() == nil)
        #expect(try meters.read() != nil)
        #expect(try MeterHistory.read(id).first?.reminder?.enabled == true)
        #expect(try MeterHistory.read(id).last?.samples.first?.balance == 17)
        let client = CampusCardClient(snapshot: try #require(credentials.snapshot), session: transport)
        restored.signIn(client, account: id, password: credentials.password, save: false)
        #expect(restored.summary.meters.map(\.address) == ["default", "manual"])
        restored.close()
        try WUSTAccount.clearSignIn(studentID: id, in: context)
        #expect(try meters.read() != nil)
        #expect(try history.read() != nil)
        _ = try WUSTAccount.recordLogin(profile: profile, password: nil, allowPasswordless: true, in: context)
        try seed()
        let next = CampusCardSession(studentID: id, resume: { CampusCardClient(snapshot: $0, session: transport) })
        next.open()
        next.signOut()
        next.close()
        #expect(UserDefaults.standard.object(forKey: reminderID + ".fireDate") == nil)
        try WUSTAccount.clearSignIn(studentID: id, in: context)
        #expect(!sync.explicitlySignedOut)
        #expect(try login.read() == nil)
        #expect(try meters.read() == nil)
        #expect(try history.read() == nil)
        #expect(!UserDefaults.standard.bool(forKey: reminderID))
        try seed()
        #expect(throws: WUSTAccount.LoginError.passwordRequired) {
            _ = try WUSTAccount.recordLogin(profile: other, password: nil, in: context)
        }
        #expect(try login.read() != nil)
        #expect(try meters.read() != nil)
        _ = try WUSTAccount.recordLogin(profile: other, password: nil, allowPasswordless: true, in: context)
        #expect(try login.read() == nil)
        #expect(try meters.read() == nil)
        #expect(try history.read() == nil)
        #expect(!UserDefaults.standard.bool(forKey: reminderID))
    }

    @Test func reuseAcrossLaunchAndRotateOnDemand() async throws {
        let id = UUID().uuidString
        let item = CampusCardCredential.item(for: id)
        defer { try? item.remove() }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CardReuseProtocol.self]
        let transport = URLSession(configuration: config)
        defer { transport.invalidateAndCancel() }
        let valid = CampusCardSessionSnapshot(accessToken: "valid", refreshToken: "refresh")
        var logins = 0
        func makeSession() -> CampusCardSession {
            CampusCardSession(studentID: id, resume: { CampusCardClient(snapshot: $0, session: transport) }) { _, _ in
                logins += 1
                return CampusCardClient(snapshot: valid, session: transport)
            }
        }
        func finish(_ model: CampusCardSession) async throws {
            for _ in 0..<200 where model.restoring || model.loading {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(!model.restoring && !model.loading)
        }
        func seed(_ token: String) throws {
            let snapshot = CampusCardSessionSnapshot(accessToken: token, refreshToken: "refresh")
            let record = CampusCardCredential(account: "demo", password: "012345", snapshot: snapshot)
            try item.write(JSONEncoder().encode(record))
        }
        CardReuseProtocol.exchanges.withLock { $0 = 0 }
        let unbound = makeSession()
        await unbound.refreshPaymentBalance()
        #expect(unbound.paymentBalance == nil)
        #expect(!unbound.signedIn)
        let original = makeSession()
        original.signIn(CampusCardClient(snapshot: valid, session: transport),
                        account: "demo", password: "fixture", save: true)
        try await finish(original)
        original.close()
        let relaunched = makeSession()
        CardReuseProtocol.paths.withLock { $0 = [] }
        await relaunched.refreshPaymentBalance()
        await relaunched.refreshPaymentBalance()
        try await finish(relaunched)
        #expect(relaunched.paymentBalance == 12)
        #expect(CardReuseProtocol.paths.withLock { $0 } == ["/server/user/info"])
        await relaunched.refreshPaymentBalance(afterPayment: true)
        try await finish(relaunched)
        #expect(CardReuseProtocol.paths.withLock { $0 } == ["/server/user/info", "/server/user/info"])
        relaunched.open()
        try await finish(relaunched)
        #expect(relaunched.summary.card == 12)
        #expect(logins == 0)
        #expect(CardReuseProtocol.exchanges.withLock { $0 } == 0)
        relaunched.close()

        try seed("expired")
        let rotated = makeSession()
        rotated.open()
        rotated.open()
        try await finish(rotated)
        #expect(rotated.summary.card == 16)
        #expect(logins == 0)
        rotated.close()
        let next = makeSession()
        next.open()
        try await finish(next)
        #expect(next.summary.card == 16)
        #expect(CardReuseProtocol.exchanges.withLock { $0 } == 1)
        #expect(logins == 0)
        next.close()

        try seed("expired")
        let retry = makeSession()
        retry.open()
        try await finish(retry)
        #expect(logins == 0)
        #expect(!retry.expired)
        #expect(CardReuseProtocol.exchanges.withLock { $0 } == 2)
        retry.refresh()
        try await finish(retry)
        #expect(CardReuseProtocol.exchanges.withLock { $0 } == 3)
        #expect(logins == 1)
        #expect(retry.summary.card == 12)
        defer { CampusCardSync(studentID: id).explicitlySignedOut = false }
        retry.signOut()
        #expect(retry.paymentBalance == nil)
        #expect(try item.read() == nil)
    }
}

nonisolated private final class CardReuseProtocol: URLProtocol, @unchecked Sendable {
    static let exchanges = Mutex(0)
    static let paths = Mutex<[String]>([])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        Self.paths.withLock { $0.append(url.path) }
        let token = request.value(forHTTPHeaderField: "Authorization")
        var status = 200
        var response = "{}"
        if url.path == "/server/auth/updateToken" {
            switch Self.exchanges.withLock({ $0 += 1; return $0 }) {
            case 1: response = #"{"success":true,"resultData":{"accessToken":"rotated","refreshToken":"next"}}"#
            case 2: status = 503
            default: status = 401
            }
        } else if token == "expired" {
            status = 401
        } else if url.path == "/server/user/info" {
            let value = token == "rotated" ? 16 : 12
            response = #"{"success":true,"resultData":{"user":{"balance":\#(value)}}}"#
        } else if url.path == "/server/utilities/typeList" {
            response = #"{"success":true,"resultData":[]}"#
        } else {
            status = 404
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status,
                            httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
