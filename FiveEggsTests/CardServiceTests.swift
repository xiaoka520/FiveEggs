import CoreGraphics
import Foundation
import Testing
@testable import FiveEggs
@testable import WUSTFoundation

@MainActor
struct CardServiceTests {
    @Test func amountAndRegistrationValidation() {
        let parse = CardPayments.LimitDraft.amount
        #expect(parse("0") == 0)
        #expect(parse("12.25") == 12.25)
        #expect(parse("1.234") == nil)
        #expect(parse("-1") == nil)
        #expect(parse("1e4") == nil)
        var form = CardRecovery.Registration(owner: "同学", number: "001", address: "服务台", phone: "01234567890")
        #expect(form.valid)
        form.phone += "1"
        #expect(!form.valid)
        form.phone = "123"
        form.owner = String(repeating: "😀", count: 16)
        #expect(!form.valid)
        form.owner = "   "
        #expect(!form.valid)
    }

    @Test func debitCategories() {
        let classify = CardDebitCategory.classify
        #expect(classify(-1, "消费", "学生食堂") == .food)
        #expect(classify(-4, nil, "南园一楼22号") == .food)
        #expect(classify(-1, "持卡人消费", "北园 2 楼") == .food)
        #expect(classify(-1, nil, "南园超市") == .shopping)
        #expect(classify(4, "退款", "北园三楼") == nil)
        #expect(classify(-1, "宿舍电费", "超市") == .utilities)
        #expect(classify(-1, nil, "u 净") == .laundry)
        #expect(classify(-1, nil, "校园超市") == .shopping)
        #expect(classify(-1, nil, "未知商户") == .other)
        #expect(classify(2, "退款", "学生食堂") == nil)
        #expect(classify(0, nil, "学生食堂") == nil)
    }

    @Test func enrichTransactions() {
        func row(_ id: String?, _ amount: Decimal, balance: Decimal? = nil) -> CampusCardTransaction {
            CampusCardTransaction(merchantName: "商户", date: "2026-12-29 12:00:00", amount: amount,
                                  balance: balance, summary: nil, createdAt: nil, transactionID: id, isDelayed: nil)
        }
        let trades = [row("a", -4), row("b", -4), row(nil, -4), row("c", -4), row("d", -4)]
        let detail = row("b", -4, balance: 30)
        let details = [row("x", -4), detail, row(nil, -4, balance: 22), row("c", 4, balance: 12),
                       row("d", -4, balance: 13), row("d", -4, balance: 14)]
        let merged = CardLedger.enriched(trades, with: details)
        #expect(merged == [trades[0], detail, trades[2], trades[3], trades[4]])
        #expect(CardLedger.enriched(trades, with: []) == trades)
    }

    @Test func serviceFailuresPreserveCardSession() async throws {
        let session = try await fixtureSession()
        defer { session.close() }
        let original = try await session.cardRequestValue { $0 }
        for reason in [WUSTFailureReason.maintenance, .inconsistent, .format, .http(503)] {
            await #expect {
                try await session.cardRead(.transactions) { _ -> Bool in throw WUSTOperation.transactions.failure(for: reason) }
            } throws: { ($0 as? WUSTFailure)?.reason == reason }
            let current = try await session.cardRequestValue { $0 }
            #expect(current.revision == original.revision)
        }
    }

    @Test func ledgerFallbacksExcludeSensitiveValues() throws {
        let secret = "not-for-ledger-logs"
        let id = UUID().uuidString
        let item = CardMonthCache.item(for: id)
        defer { try? item.remove() }
        try item.write(Data(secret.utf8))
        let cache = CardMonthCache(studentID: id, scope: .init(card: secret, transactionType: "0", topUp: false))
        #expect(cache.needsFetch(.now))
        let error = URLError(.timedOut, userInfo: [NSLocalizedDescriptionKey: secret])
        CardLedgerDiagnostic.balanceLookup.record(error)
        CardLedgerDiagnostic.cacheWrite.record(error)
        CardLedgerDiagnostic.balanceLookup.record(CancellationError())
        #if DEBUG
        let logs = AppDebug.entries.filter { $0.contains("card.ledger.") }
        #expect(logs.contains { $0.contains("cacheRead invalidCache") })
        #expect(logs.contains { $0.contains("balanceLookup code=net.002 diagnostic=") })
        #expect(logs.contains { $0.contains("cacheWrite writeFailed") })
        #expect(!logs.contains { $0.contains(secret) || $0.contains(id) })
        #endif
    }

    @Test func transactionPageIdentityAndIncomingAdjustments() async throws {
        func row(_ id: String?, _ amount: Decimal, _ summary: String) -> CampusCardTransaction {
            .init(merchantName: "学生食堂", date: "2026-12-29 12:00:00", amount: amount,
                  balance: nil, summary: summary, createdAt: nil, transactionID: id, isDelayed: nil)
        }
        let first = [row("a", -5, "消费"), row(nil, -5, "消费"), row("r", 5, "退款")]
        let second = [row("b", -5, "消费"), row(nil, -5, "消费"), row("c", 5, "冲正")]
        func load(_ next: [CampusCardTransaction]) async throws -> CardMonthlySummary {
            try await CardMonthlySummary.load(tradeName: "全部") { number in
                .init(records: number == 1 ? first : next, totalCount: 6, page: number, pageSize: 3)
            }
        }
        let summary = try await load(second)
        #expect(summary.count == 4)
        #expect(summary.total == 20)
        #expect(summary.amounts[.food] == 20)
        do {
            _ = try await load([first[0], second[1], second[2]])
            Issue.record("Repeated transaction ID should invalidate the monthly total")
        } catch let error as WUSTFailure {
            #expect(error.code == .inconsistent)
            #expect(!error.requiresReauthentication)
        }
    }

    @Test func monthlySpending() async throws {
        let session = try await fixtureSession()
        defer { session.close() }
        let types = try await session.cardRequestValue { try await $0.fetchTransactionTypes() }
        let trade = try #require(types.first)
        func fetch(_ page: Int) async throws -> CampusCardTransactionPage {
            try await session.cardRequestValue {
                try await $0.fetchTransactions(query: .init(type: trade, pageSize: 4), page: page)
            }
        }
        let topUps = try await CardMonthlySummary.load(tradeName: "充值", page: fetch)
        #expect(topUps.total == 150)
        #expect(topUps.count == 3)
        #expect(topUps.categories.isEmpty)
        let spending = try await CardMonthlySummary.load(tradeName: "全部", page: fetch)
        #expect(spending.count == 9)
        #expect(spending.total == 115.50)
        #expect(spending.categories == [.utilities, .food, .shopping])
        #expect(spending.amounts[.food] == 37.50)
        let frame = CGRect(x: 10, y: 10, width: 300, height: 200)
        #expect(spending.category(at: CGPoint(x: 250, y: 110), in: frame) == .utilities)
        #expect(spending.category(at: CGPoint(x: 70, y: 110), in: frame) == .food)
        #expect(spending.category(at: CGPoint(x: 120, y: 30), in: frame) == .shopping)
        #expect(spending.category(at: CGPoint(x: 160, y: 110), in: frame) == nil)
        #expect(spending.category(at: CGPoint(x: 15, y: 110), in: frame) == nil)
        #expect(spending.category(at: CGPoint(x: 277, y: 110), in: frame, tracking: true) == .utilities)
        #expect(spending.category(at: CGPoint(x: 95, y: 110), in: frame, tracking: true) == .food)
        #expect(spending.category(at: CGPoint(x: 160, y: 110), in: frame, tracking: true) == nil)
        let calendar = CardLedger.calendar
        let march = try #require(calendar.date(from: DateComponents(year: 2024, month: 3, day: 1)))
        let february = try #require(calendar.date(byAdding: .month, value: -1, to: march))
        let range = CardMonthlySummary.range(for: february, now: march)
        #expect(range == february...march.addingTimeInterval(-1))
        #expect(spending.maximum == 20)
        #expect(spending.average == Decimal(115.5) / 9)
        #expect(topUps.maximum == 50)
        #expect(spending.dailyAverage(for: february, now: march) == Decimal(115.5) / 29)
        #expect(spending.dailyAverage(for: march, now: march) == 115.50)
        let months = CardMonthlySummary.months(ending: march)
        #expect(months.map { calendar.component(.month, from: $0) } == [10, 11, 12, 1, 2, 3])
        #expect(months.last == march)
        #expect(spending.change(from: spending, month: march, now: march) == nil)
        #expect(spending.change(from: spending, month: february, now: march) == 0)
        #expect(spending.change(from: CardMonthlySummary(isTopUp: false), month: february, now: march) == nil)
        #expect(CardMonthlySummary.range(for: march, now: march).upperBound == march)
        do {
            _ = try await CardMonthlySummary.load(tradeName: "全部") { page in
                try await session.cardRead(.transactions) {
                    try await $0.fetchTransactions(query: .init(type: trade, pageSize: 50), page: page)
                }
            }
            Issue.record("Inconsistent page count was accepted")
        } catch let failure as WUSTFailure {
            #expect(failure.operation == .transactions)
            #expect(failure.code == .inconsistent)
            #expect(!failure.requiresReauthentication)
        }
    }

    @Test func monthlyCacheAcrossLaunchAndRollover() throws {
        let id = UUID().uuidString
        let scope = CardMonthCache.Scope(card: id, transactionType: "0", topUp: false)
        defer { try? CardMonthCache.item(for: id).remove() }
        let calendar = CardLedger.calendar
        let december = try #require(calendar.date(from: DateComponents(year: 2026, month: 12)))
        let january = try #require(calendar.date(byAdding: .month, value: 1, to: december))
        let summary = CardMonthlySummary(isTopUp: false)
        var cache = CardMonthCache(studentID: id, scope: scope)
        try cache.save(summary, for: december, requestedAt: january.addingTimeInterval(-1))
        var reopened = CardMonthCache(studentID: id, scope: scope)
        #expect(reopened.summary(for: december) == summary)
        #expect(reopened.needsFetch(december))
        try reopened.save(summary, for: december, requestedAt: january)
        let complete = CardMonthCache(studentID: id, scope: scope)
        #expect(!complete.needsFetch(december))
        #expect(complete.needsFetch(january))
        let item = CardMonthCache.item(for: id)
        let data = try #require(try item.read())
        var old = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        old[0].removeValue(forKey: "categoryVersion")
        try item.write(JSONSerialization.data(withJSONObject: old))
        let stale = CardMonthCache(studentID: id, scope: scope)
        #expect(stale.summary(for: december) == summary)
        #expect(stale.needsFetch(december))
        #expect(CardMonthCache(studentID: UUID().uuidString, scope: scope).summary(for: december) == nil)
        for other in [CardMonthCache.Scope(card: id, transactionType: "2", topUp: false),
                      CardMonthCache.Scope(card: id, transactionType: "1", topUp: true),
                      CardMonthCache.Scope(card: "other", transactionType: "0", topUp: false)] {
            #expect(CardMonthCache(studentID: id, scope: other).summary(for: december) == nil)
        }
        let session = CampusCardSession(studentID: id)
        defer { CampusCardSync(studentID: id).explicitlySignedOut = false }
        session.signOut()
        #expect(try CardMonthCache.item(for: id).read() == nil)
    }

    @Test func sharedSessionAndSingleAttempt() async throws {
        let session = try await fixtureSession()
        defer { session.close() }
        let filters = try await session.cardRequestValue { try await $0.fetchBalanceFilters() }
        let account = try #require(filters.accounts.first)
        let trade = try #require(filters.tradeTypes.first)
        let ledger = try await session.cardRequestValue { try await $0.fetchTransactions(query: .init(type: trade, account: account, pageSize: 4)) }
        #expect(ledger.hasMore)
        #expect(ledger.records.first?.isDelayed == true)
        #expect(ledger.records.first?.balance == nil)
        let payments = try await session.cardRequestValue { try await $0.paymentSettings() }
        #expect(payments.facePayEnabled == false)
        #expect(payments.virtualCard?.daily == 80)
        #expect(payments.physicalCard?.daily == 200)
        #expect(try await session.cardRequestValue { try await $0.lostCardNotices() }.count == 1)
        #expect(try await session.cardRequestValue { try await $0.fetchPickupRecords() }.first?.ownerID == "001")
        for card in [CampusCardPaymentCard.physical, .virtual] {
            try await session.submitCardChange {
                try await $0.updatePaymentLimits(for: card, perTransaction: 20, daily: 100)
            }
        }
        try await session.submitCardChange { try await $0.disableFacePay() }
        try await session.submitCardChange {
            try await $0.registerFoundCard(ownerName: "示例", ownerID: "001", address: "服务台", phone: "00000000000")
        }
        var attempts = 0
        do {
            try await session.submitCardChange { _ in
                attempts += 1
                do {
                    try await session.submitCardChange { _ in attempts += 1 }
                } catch is CancellationError {}
                throw URLError(.timedOut)
            }
            Issue.record("Unexpected success")
        } catch let error as URLError { #expect(error.code == .timedOut) }
        #expect(attempts == 1)
        #expect(!session.submittingCardChange)
        await #expect(throws: CancellationError.self) {
            try await session.cardRequestValue { _ in session.close() }
        }
    }
}

@MainActor
private func fixtureSession() async throws -> CampusCardSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [CardServiceTransport.self]
    let client = CampusCardClient(token: "fixture", session: URLSession(configuration: config))
    let id = UUID().uuidString
    let session = CampusCardSession(studentID: id)
    session.signIn(client, account: id, password: "", save: false)
    for _ in 0..<250 where session.restoring || session.loading {
        try await Task.sleep(for: .milliseconds(10))
    }
    return session
}

nonisolated private final class CardServiceTransport: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        let result: String
        switch url.lastPathComponent {
        case "info":
            result = #"{"user":{"idSerial":"001","balance":68,"cardStatus":1,"maxAmtCard":50,"maxAmtTotalCard":200,"qrcodeStatus":true,"maxAmtQrcode":30,"maxAmtTotalQrcode":80}}"#
        case "payConfig": result = #"{"facePayEnable":false}"#
        case "tradeListConfig": result = #"{"accTypes":[{"typeCode":"01","typeName":"校园卡","balance":68}],"tradeTypes":[{"type":0,"name":"全部"}]}"#
        case "tradeListType": result = #"[{"type":"00","name":"全部"},{"type":"01","name":"消费"}]"#
        case "tradeListByPage":
            result = #"""
            {"list":[
              {"merchantName":"学生食堂","date":"2026-12-25","amt":"-12.50"},
              {"merchantName":"校园超市","date":"2026-12-24","amt":"-6.00"},
              {"merchantName":"宿舍电费","date":"2026-12-24","amt":"-20"},
              {"merchantName":"充值","date":"2026-12-24","amt":"50.00"}
            ],"totalCount":12}
            """#
        case "balanceTradeList":
            result = #"""
            {"list":[
              {"merchantName":"学生食堂","date":"2026-12-25 12:08","amt":"12.50","in":"0","delay":1,"journo":"00123","summary":"消费"},
              {"merchantName":"校园超市","date":"2026-12-24 20:09","amt":"6.00","in":"0","balance":"80.50"},
              {"merchantName":"宿舍电费","date":"2026-12-24 10:12","amt":"20","in":"0","balance":"86.50"},
              {"merchantName":"充值","date":"2026-12-24 08:33","amt":"50.00","in":"1","balance":"106.50"}
            ],"totalCount":12}
            """#
        case "lossList": result = #"[{"publishTime":"2026-12-25","address":"图书馆服务台","contactUsername":"服务台","tel":"00000000000"}]"#
        case "pickupList": result = #"[{"publishTime":"2026-12-25","username":"示例同学","idSerial":"001"}]"#
        case "updateLimit", "updateFacePay", "pickup": result = "null"
        case "transaction": result = #""fixture-id""#
        case "typeList": result = "[]"
        default: client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"success":true,"resultData":\#(result)}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
