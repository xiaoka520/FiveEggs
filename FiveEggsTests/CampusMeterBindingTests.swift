import Foundation
import Synchronization
import Testing
@testable import WUSTFoundation
@testable import FiveEggs

@MainActor
@Suite(.serialized)
struct CampusMeterBindingTests {
    @Test func restoreOnlyAddressesThenFetchFreshReadings() async throws {
        let id = UUID().uuidString
        let store = CampusMeterPreferences.item(for: id)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MeterBindingProtocol.self]
        let transport = URLSession(configuration: config)
        MeterBindingProtocol.state.withLock { $0 = .init() }
        defer {
            try? store.remove()
            try? MeterHistory.item(for: id).remove()
            try? CampusCardCredential.item(for: id).remove()
            transport.invalidateAndCancel()
        }
        func session() -> CampusCardSession {
            CampusCardSession(studentID: id, resume: { CampusCardClient(snapshot: $0, session: transport) }) { _, _ in
                Issue.record("Unexpected password login")
                throw CampusCardError.loginFailed
            }
        }
        func finish(_ model: CampusCardSession) async throws {
            for _ in 0..<200 where model.loading || model.restoring {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(!model.loading && !model.restoring)
        }
        let first = session()
        first.signIn(CampusCardClient(token: "fixture", session: transport), account: "card1", password: "fixture", save: true)
        try await finish(first)
        let choices = try await first.locations(under: nil)
        var selected = first.selection
        selected.toggle([choices[1]])
        first.select(selected, confirmed: nil)
        try await finish(first)
        let saved = try #require(try store.read())
        let json = try #require(try JSONSerialization.jsonObject(with: saved) as? [String: Any])
        #expect(Set(json.keys) == ["account", "primary", "additional", "additionalModifiedAt"])
        for name in ["primary", "additional"] {
            let entry = try #require(json[name] as? [String: Any])
            #expect(Set(entry.keys) == ["address", "fields"])
        }
        first.close()
        let history = try MeterHistory.read(id)
        try #require(history.count == 2)
        // Include a newer-looking sample from a different account at the same address.
        let other = MeterHistory(account: "other", meter: history[0].meter,
                                 samples: [.init(date: .now, quantity: 999, balance: 999)])
        try MeterHistory.item(for: id).write(PropertyListEncoder().encode([other] + history))
        MeterBindingProtocol.state.withLock { $0.unavailable = true }
        let offline = session()
        offline.open()
        try await finish(offline)
        #expect(offline.summary.meters.map { $0.historicalSample?.quantity } == [12, 12])
        #expect(offline.summary.meters.allSatisfy { !$0.hasReading && $0.history?.account == "card1" })
        #expect(!offline.canEditMeters)
        #expect(MeterBindingProtocol.state.withLock { $0.writes } == 0)
        offline.close()
        MeterBindingProtocol.state.withLock { $0.unavailable = false }
        MeterBindingProtocol.state.withLock { $0.quantity = 21; $0.reads = 0; $0.checks = 0; $0.holdLocation = true }
        let second = session()
        second.open()
        #expect(second.summary.meters.map(\.address) == ["1室", "2"])
        #expect(!second.summary.hasReadings)
        #expect(second.summary.meters.allSatisfy { $0.quantity == nil && $0.balance == nil && $0.price == nil })
        // Keep the location response pending until the primary has been published.
        for _ in 0..<200 {
            if second.summary.meters.first?.quantity == 21,
               MeterBindingProtocol.state.withLock({ $0.pendingLocation != nil }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(second.summary.meters.map(\.quantity) == [21, nil])
        let pending = MeterBindingProtocol.state.withLock { state in
            state.holdLocation = false
            defer { state.pendingLocation = nil }
            return state.pendingLocation
        }
        try #require(pending).startLoading()
        try await finish(second)
        #expect(second.summary.meters.map(\.quantity) == [21, 21])
        #expect(MeterBindingProtocol.state.withLock { $0.reads } == 2)
        #expect(MeterBindingProtocol.state.withLock { $0.checks } == 1)
        #expect(second.selection.additional?.last != choices[1])
        #expect(second.selection.additional?.last?.bookmark == choices[1].bookmark)
        MeterBindingProtocol.state.withLock { $0.quantity = 30 }
        second.refresh()
        #expect(second.summary.meters.map(\.quantity) == [21, 21])
        try await finish(second)
        #expect(second.summary.meters.map(\.quantity) == [30, 30])
        #expect(try store.read() == saved)
        var reduced = second.selection
        reduced.toggle(try #require(reduced.additional))
        second.select(reduced, confirmed: nil)
        try await finish(second)
        second.close()
        let third = session()
        third.open()
        #expect(third.summary.meters.count == 1)
        try await finish(third)
        #expect(third.selection.additional == nil)
        #expect(MeterBindingProtocol.state.withLock { $0.writes } == 0)
        let retained = try #require(try store.read())
        third.signOut()
        #expect(try CampusCardCredential.item(for: id).read() == nil)
        #expect(try store.read() == retained)
    }

    @Test func onlyConfirmedPrimaryChangesWriteOnce() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MeterBindingProtocol.self]
        let transport = URLSession(configuration: config)
        let model = CampusCardSession(studentID: UUID().uuidString)
        defer { model.signOut(); transport.invalidateAndCancel() }
        MeterBindingProtocol.state.withLock { $0 = .init() }
        let client = CampusCardClient(token: "fixture", session: transport)
        func finish() async throws {
            for _ in 0..<200 where model.loading || model.restoring {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(!model.loading && !model.restoring)
        }
        func writes() -> Int { MeterBindingProtocol.state.withLock { $0.writes } }
        model.signIn(client, account: "demo", password: "fixture", save: false)
        try await finish()
        let choices = try await model.locations(under: nil)
        try #require(choices.count == 2)
        #expect(model.selection.primary == choices[0])
        var pair = model.selection
        pair.toggle([choices[1]])
        model.select(pair, confirmed: nil)
        try await finish()
        model.refresh()
        try await finish()
        #expect(model.selection.primary == choices[0])
        #expect(model.selection.additional?.last == choices[1])
        #expect(writes() == 0)

        pair.swap()
        model.select(pair, confirmed: nil)
        #expect(!model.loading)
        #expect(writes() == 0)
        model.select(pair, confirmed: choices[1])
        model.select(pair, confirmed: choices[1])
        try await finish()
        #expect(writes() == 1)
        #expect(model.selection.primary == choices[1])
        #expect(model.selection.additional?.last == choices[0])

        MeterBindingProtocol.state.withLock { $0.room = nil }
        model.refresh()
        try await finish()
        #expect(model.selection.primary == nil)
        #expect(model.canEditMeters)
        #expect(writes() == 1)
        let first = MeterSelection(defaultPath: [choices[0]])
        model.select(first, confirmed: nil)
        #expect(!model.loading)
        model.select(first, confirmed: choices[0])
        try await finish()
        #expect(writes() == 2)
        #expect(model.selection.primary == choices[0])
        model.refresh()
        try await finish()
        #expect(writes() == 2)

        MeterBindingProtocol.state.withLock { $0.unavailable = true }
        model.refresh()
        try await finish()
        #expect(!model.canEditMeters)
        model.select(pair, confirmed: choices[1])
        #expect(writes() == 2)
    }
}

nonisolated private final class MeterBindingProtocol: URLProtocol, @unchecked Sendable {
    struct State: Sendable {
        var room: String? = "1"
        var writes = 0
        var unavailable = false
        var quantity = 12
        var reads = 0
        var checks = 0
        var holdLocation = false
        var pendingLocation: MeterBindingProtocol?
    }
    static let state = Mutex(State())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        var status = 200
        var data = "{}"
        switch url.path {
        case "/server/user/info": data = #"{"user":{"balance":5}}"#
        case "/server/utilities/typeList":
            Self.state.withLock { $0.checks += 1 }
            data = #"[{"utilityType":"electric","enable":true}]"#
        case "/server/utilities/config":
            let state = Self.state.withLock { $0 }
            if state.unavailable { status = 503 }
            if let room = state.room {
                data = #"{"location":{"room":"\#(room)","roomName":"\#(room)室"}}"#
            }
        case "/server/utilities/location":
            if Self.state.withLock({ state in
                guard state.holdLocation else { return false }
                state.pendingLocation = self
                return true
            }) { return }
            data = #"{"locationType":"room","end":true,"locationList":[{"id":"1","name":"1"},{"id":"2","name":"2"}]}"#
        case "/server/utilities/account":
            let quantity = Self.state.withLock { $0.reads += 1; return $0.quantity }
            data = #"{"templateList":[{"code":"quantity","value":\#(quantity),"unit":"度"}]}"#
        case "/server/utilities/bind":
            // The second write is accepted, but the client receives a gateway error.
            status = Self.state.withLock { state in
                state.writes += 1
                state.room = state.writes == 1 ? "2" : "1"
                return state.writes == 1 ? 200 : 502
            }
        default: status = 404
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status,
                            httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{\"success\":true,\"resultData\":\(data)}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
