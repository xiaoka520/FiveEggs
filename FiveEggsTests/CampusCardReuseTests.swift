import Foundation
import Synchronization
import Testing
@testable import FiveEggs
@testable import WUSTFoundation

@MainActor
struct CampusCardReuseTests {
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
            let record = CampusCardCredential(account: "demo", password: "fixture", snapshot: snapshot)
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
