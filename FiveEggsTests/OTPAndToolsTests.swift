import Foundation
import Security
import Testing
import WUSTFoundation
@testable import FiveEggs

struct OTPAndToolsTests {
    @Test func otpSyncInheritsLegacyPreferencePerAccount() throws {
        let suite = "otp-test-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = UUID().uuidString, b = UUID().uuidString
        #expect(CampusOTPSecretStore.syncEnabled(for: a, defaults: defaults))
        defaults.set(false, forKey: "campusOTPICloudSync")
        #expect(!CampusOTPSecretStore.syncEnabled(for: a, defaults: defaults))
        defaults.set(true, forKey: CampusOTPSecretStore.syncKey(a))
        let restored = try #require(UserDefaults(suiteName: suite))
        #expect(CampusOTPSecretStore.syncEnabled(for: a, defaults: restored))
        #expect(!CampusOTPSecretStore.syncEnabled(for: b, defaults: restored))
        #expect(!restored.bool(forKey: "campusOTPICloudSync"))
    }

    #if targetEnvironment(simulator)
    @Test func otpSyncMovesOnlySelectedAccount() async throws {
        let a = UUID().uuidString, b = UUID().uuidString
        let store = CampusOTPSecretStore()
        let host = WUSTLoginClient.otpHost
        defer {
            for id in [a, b] {
                try? store.delete(account: id, host: host)
                UserDefaults.standard.removeObject(forKey: CampusOTPSecretStore.syncKey(id))
            }
        }
        func exists(_ id: String, synced: Bool) -> Bool {
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "WUSTFoundation.OTP." + host,
                kSecAttrAccount as String: id, kSecAttrSynchronizable as String: synced]
            return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
        }
        for id in [a, b] {
            try CampusOTPSecretStore.setSynchronization(true, for: id)
            try store.save(OTPSecret(seed: Data(id.utf8)), account: id, host: host)
        }
        try CampusOTPSecretStore.setSynchronization(false, for: b)
        #expect(exists(a, synced: true))
        #expect(exists(b, synced: false))
        #expect(!exists(b, synced: true))
        _ = try store.load(account: a, host: host)
        _ = try store.load(account: b, host: host)
        #expect(exists(a, synced: true))
        #expect(exists(b, synced: false))
        try CampusOTPSecretStore.setSynchronization(true, for: b)
        #expect(exists(b, synced: true))
        #expect(!exists(b, synced: false))
        #expect(try await CampusOTPSecretStore.isConfigured(for: b))
        try await CampusOTPSecretStore.deleteConfirmedToken(for: b)
        #expect(try await !CampusOTPSecretStore.isConfigured(for: b))
        #expect(try await CampusOTPSecretStore.isConfigured(for: a))
        #expect(exists(a, synced: true))
    }
    #endif

    @Test @MainActor func loginReturnIsOneShotAndNeverReplaysActions() {
        var path = FiveEggsRuntime.LoginReturn()
        path.remember(.grades, studentID: "A")
        #expect(path.consume(studentID: "A") == .grades)
        #expect(path.consume(studentID: "A") == nil)
        path.remember(.exams, studentID: "A")
        #expect(path.consume(studentID: "B") == nil)
        #expect(path.consume(studentID: "A") == nil)
        for tool in [CampusTool.laundry, .campusCard, .evaluation] {
            path.remember(tool, studentID: "A")
            #expect(path.consume(studentID: "A") == nil)
        }
    }

    @Test @MainActor func toolSwitchWaitsForBothReturnEvents() {
        for gridFirst in [true, false] {
            var selection = ToolSelection()
            selection.select(.library)
            selection.select(.grades)
            #expect(selection.selected == .library)
            selection.beginReturn()
            selection.select(.library)
            selection.select(.grades)
            selection.select(.exams)
            if gridFirst { selection.finishReturn() } else { selection.selected = nil }
            #expect(selection.next == nil)
            if gridFirst { selection.selected = nil } else { selection.finishReturn() }
            #expect(selection.next == .exams)
            selection.openNext(available: [.library, .exams])
            #expect(selection.selected == .exams)
            #expect(selection.next == nil)
        }
    }

    @Test @MainActor func tapAfterGridAppearsBeforeBindingClears() {
        var selection = ToolSelection()
        selection.select(.library)
        selection.beginReturn()
        selection.finishReturn()
        selection.select(.exams)
        #expect(selection.selected == .library)
        selection.selected = nil
        #expect(selection.next == .exams)
        selection.openNext(available: [.library])
        #expect(selection.selected == nil)
        #expect(selection.next == nil)
    }

    @Test @MainActor func cancelledReturnDiscardsTap() {
        var selection = ToolSelection()
        selection.select(.library)
        selection.beginReturn()
        selection.select(.exams)
        selection.cancelReturn()
        #expect(selection.selected == .library)
        selection.selected = nil
        #expect(selection.next == nil)
        selection.select(.grades)
        #expect(selection.selected == .grades)
    }

    @Test func codeAndCountdownShareTheSameBoundary() throws {
        let seed = Data("12345678901234567890".utf8)
        for period in [30, 60] {
            let secret = try OTPSecret(seed: seed, parameters: .init(period: Double(period)))
            let boundary = Date(timeIntervalSince1970: Double(2 * period))
            let previous = try OTPReading(secret: secret, at: boundary.addingTimeInterval(-0.01))
            #expect(previous.code == "287082")
            #expect(previous.remaining(at: boundary.addingTimeInterval(-0.01)) == 1)
            #expect(previous.remaining(at: boundary) == nil)
            let current = try OTPReading(secret: secret, at: boundary)
            #expect(current.code == "359152")
            #expect(current.remaining(at: boundary) == period)
            #expect(current.remaining(at: boundary.addingTimeInterval(-1)) == nil)
        }
        let sample = try OTPReading(secret: OTPSecret(seed: seed), at: Date(timeIntervalSince1970: 1_111_111_109))
        #expect(sample.code == "081804")
    }

    @Test @MainActor func campusCardRetryWindow() throws {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var record = CampusCardCredential(account: "test", password: "fixture")
        let initial = record.reserve(at: start)
        let retry = record.reserve(at: start.addingTimeInterval(5))
        #expect(initial == .initial)
        #expect(retry == .retry)
        let bytes = try JSONEncoder().encode(record)
        var restored = try JSONDecoder().decode(CampusCardCredential.self, from: bytes)
        let blocked = restored.reserve(at: start.addingTimeInterval(1804))
        let next = restored.reserve(at: start.addingTimeInterval(1805))
        let nextRetry = restored.reserve(at: start.addingTimeInterval(1806))
        #expect(blocked == nil)
        #expect(next == .initial)
        #expect(nextRetry == .retry)
    }

    @Test @MainActor func campusCardRetrySurvivesRelaunch() async throws {
        let id = UUID().uuidString
        let item = CampusCardCredential.item(for: id)
        defer { try? item.remove() }
        try item.write(JSONEncoder().encode(CampusCardCredential(account: "test", password: "12a456")))
        let invalid = CampusCardSession(studentID: id) { _, _ in
            Issue.record("Invalid saved password submitted")
            throw CampusCardError.loginFailed
        }
        invalid.open()
        for _ in 0..<100 where invalid.restoring { await Task.yield() }
        #expect(invalid.expired && !invalid.restoring)
        invalid.close()
        try item.write(JSONEncoder().encode(CampusCardCredential(account: "test", password: "012345")))
        var attempts = 0
        for _ in 0..<3 {
            let session = CampusCardSession(studentID: id) { _, _ in
                attempts += 1
                throw CampusCardError.loginFailed
            }
            session.open()
            session.open()
            for _ in 0..<100 where session.restoring { await Task.yield() }
            #expect(!session.restoring)
            #expect(attempts == 2)
            session.close()
        }
        let other = CampusCardSession(studentID: UUID().uuidString)
        other.open()
        #expect(!other.hasSavedLogin)
        let current = CampusCardSession(studentID: id)
        current.signOut()
        #expect(try item.read() == nil)
    }

    @Test @MainActor func meterSymbolRequiresUnambiguousUsage() {
        #expect(MeterStyle("302 · 照明").symbol == "lightbulb.fill")
        #expect(MeterStyle("302 · 空调").symbol == "snowflake")
        for name in ["303", "综合用电", "照明和空调", "非空调", nil] {
            #expect(MeterStyle(name).symbol == "bolt.fill")
        }
    }

    @Test @MainActor func meterSelectionLimitsAndReplaces() {
        nonisolated struct Choice: ElectricityChoice {
            let name: String
            var id: Self { self }
            var address: String { name }
            var kind: CampusElectricityLocation.Kind { .room }
            var isMeter: Bool { true }
        }
        let a = Choice(name: "照明"), b = Choice(name: "空调"), c = Choice(name: "其他")
        var selection = MeterSelection<Choice>()
        selection.toggle([a])
        selection.toggle([b])
        selection.toggle([c])
        #expect(selection.paths == [[a], [b]])
        selection.toggle([a])
        selection.toggle([c])
        #expect(selection.paths == [[b], [c]])
        #expect(selection.number(of: a) == nil)
        #expect(selection.number(of: b) == 1)
        #expect(selection.number(of: c) == 2)
        #expect(selection.primary == b)
        selection.swap()
        #expect(selection.number(of: c) == 1)
        #expect(selection.number(of: b) == 2)
        #expect(selection.primary == c)
    }

    @Test @MainActor func campusCardBalancePreservesZeroAndUsesMeterFallback() {
        var result = CampusCardResult()
        #expect(result.displayedCard == nil)
        result.fallback = 35
        #expect(result.displayedCard == 35)
        result.card = 0
        #expect(result.displayedCard == 0)
    }

    @Test @MainActor func toolAccessTracksSessionAndFeatureFlags() {
        #expect(CampusTool.available(signedIn: true, demo: false, shuttle: true, notices: true) == CampusTool.allCases)
        let demo = CampusTool.available(signedIn: false, demo: true, shuttle: false, notices: false)
        #expect(demo.contains(.exams))
        #expect(demo.filter(\.usesMiniCard) == [.chaoxing, .zhihuishu, .weLearn, .educg, .pta])
        #expect(Set(demo).isDisjoint(with: [.shuttle, .notices]))
        #expect(CampusTool.available(signedIn: false, demo: false, notices: true) == [.laundry])
        #expect(CampusTool.available(signedIn: false, demo: true, notices: true).contains(.notices))
        #expect(CampusTool.available(signedIn: false, demo: false, notices: false) == [.laundry])
    }

    @Test @MainActor func toolOrderStaysInsideEachSection() {
        let all = CampusTool.allCases
        #expect(all.filter(\.usesMiniCard) == [.chaoxing, .zhihuishu, .weLearn, .educg, .pta])
        #expect(CampusTool.Category.allCases == [.academics, .life, .services])
        #expect(ToolOrder("").visible(all, in: .services) == [.library, .shuttle])
        #expect(ToolOrder("shuttle,library").visible(all, in: .services) == [.shuttle, .library])
        var order = ToolOrder("unknown,grades,grades")
        let visible = order.visible(all.filter { $0 != .exams }, in: .academics)
        order.move([.training], before: .grades, in: visible)
        let restored = ToolOrder(order.stored)
        #expect(restored.visible(all, in: .academics) == [.training, .exams, .grades, .credits, .secondClass, .evaluation])
        order.move([.library], before: .grades, in: visible)
        order.move([.zhihuishu], before: .grades, in: visible)
        #expect(order.stored == restored.stored)
        order.move([.shuttle], before: nil, in: [.shuttle, .library])
        #expect(order.visible(all, in: .services) == [.library, .shuttle])
        #expect(order.visible(all, in: .life) == [.laundry, .campusCard, .notices])
        #expect(ToolOrder("notices,campusCard,laundry").visible(all, in: .life) == [.notices, .campusCard, .laundry])
        order.move([.weLearn], before: .chaoxing, in: order.platforms(all))
        #expect(ToolOrder(order.stored).platforms(all) == [.weLearn, .chaoxing, .zhihuishu, .educg, .pta])
        #expect(order.visible(all, in: .academics) == restored.visible(all, in: .academics))
    }
}
