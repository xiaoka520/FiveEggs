import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct NoticeDisplayTests {
    private func notices(_ dates: [String]) -> [NoticeSummary] {
        dates.enumerated().map { index, date in
            NoticeSummary(source: .campus, title: "Notice \(index)",
                          url: NoticeSource.campus.listURL, publishedDate: date)
        }
    }

    @Test func sameDayNoticesKeepSeparateCardsAndPinnedOrder() {
        let items = notices(["2026-12-01", "2026-12-12", "2026-12-12", "2026-12-01", "2026-11-30"])
        let rows = NoticeEntry.rows(items)
        #expect(rows.map(\.notice) == items)
        #expect(rows.map(\.id) == [0, 1, 2, 3, 4])
        #expect(rows.map(\.startsMonth) == [true, false, false, false, true])
        #expect(rows[1].date == rows[2].date)
        #expect(rows[1].date == Date(timeIntervalSince1970: 1797033600))
    }

    @Test func retainsNoticesWithMissingOrUnexpectedDates() {
        #expect(NoticeEntry.rows([]).isEmpty)
        let items = notices(["", "unknown", "2026-01-02"])
        let rows = NoticeEntry.rows(items)
        #expect(rows.map(\.notice) == items)
        #expect(rows.first?.date == nil)
        #expect(rows.last?.date != nil)
    }
}

extension NoticeDisplayTests {
    private func page(_ numbers: [Int], at url: URL? = nil, next: URL? = nil) throws -> NoticePage {
        let rows = numbers.map {
            "<li><a href='/info/1501/\($0).htm'>通知 \($0)</a><time>2026-12-12</time></li>"
        }.joined()
        let pager = next.map { "<div class='p_pages'><a href='\($0.absoluteString)'>下一页</a></div>" } ?? ""
        return try NoticeListParser().parse(from: "<ul>\(rows)</ul>\(pager)", source: .campus,
                                            sourceURL: url ?? NoticeSource.campus.listURL)
    }

    @Test func clearingNoticeCacheEndsTheInitialLoad() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: UUID().uuidString, root: root)
        var calls = 0
        let feed = NoticeFeed(source: .campus) { _, _ in
            calls += 1
            if calls == 1 { try await cache.clear() }
            return try page([calls])
        }
        await feed.load(nil, cache: cache)
        #expect(feed.failure is CancellationError)
        #expect(!feed.refreshing && !feed.hasPage && feed.rows.isEmpty)
        await feed.load(nil, cache: cache)
        #expect(!feed.failed && feed.rows.first?.notice.title == "通知 2")
    }

    @Test func freshNoticeAppearanceSkipsFetchButRefreshDoesNot() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: UUID().uuidString, root: root)
        var calls = 0
        func make() -> NoticeFeed {
            NoticeFeed(source: .campus) { _, _ in
                calls += 1
                if calls == 3 { throw URLError(.cancelled) }
                return try page([calls])
            }
        }
        await make().load(nil, cache: cache)
        let feed = make()
        await feed.load(nil, cache: cache, onAppearance: true)
        #expect(calls == 1 && feed.rows.first?.notice.title == "通知 1")
        #expect(!feed.showingCache && !feed.refreshing)
        await feed.load(nil, cache: cache)
        #expect(calls == 2 && feed.rows.first?.notice.title == "通知 2")
        await feed.load(nil, cache: cache)
        #expect(!feed.failed && !feed.refreshing && !feed.showingCache)
        #expect(feed.rows.first?.notice.title == "通知 2")
    }

    @Test func appendsOnceAndStopsAtRepeatedPage() async throws {
        let second = try #require(URL(string: "https://www.wust.edu.cn/index/tzgg/2.htm"))
        var requests = 0
        let feed = NoticeFeed(source: .campus) { _, url in
            requests += 1
            await Task.yield()
            return try url == nil ? page([1, 2], next: second) : page([2, 3], at: url, next: NoticeSource.campus.listURL)
        }
        await feed.load(nil, cache: nil)
        #expect(feed.next == second)
        async let one: Void = feed.load(second, cache: nil)
        async let two: Void = feed.load(second, cache: nil)
        _ = await (one, two)
        #expect(requests == 2)
        #expect(feed.rows.map(\.notice.title) == ["通知 1", "通知 2", "通知 3"])
        #expect(feed.rows.map(\.startsMonth) == [true, false, false])
        #expect(feed.next == nil)
    }

    @Test func failedPageKeepsRowsAndRetriesSameURL() async throws {
        let second = try #require(URL(string: "https://www.wust.edu.cn/index/tzgg/2.htm"))
        var offline = true
        let feed = NoticeFeed(source: .campus) { _, url in
            guard url != nil else { return try page([1], next: second) }
            if offline { throw URLError(.timedOut) }
            return try page([2], at: url)
        }
        await feed.load(nil, cache: nil)
        await feed.load(second, cache: nil)
        #expect(feed.failed && feed.rows.count == 1 && feed.next == second)
        offline = false
        await feed.load(second, cache: nil)
        #expect(!feed.failed && feed.rows.count == 2 && feed.next == nil)
    }

    @Test func refreshingFirstPagePreservesLoadedPagesAndCursor() async throws {
        let second = try #require(URL(string: "https://www.wust.edu.cn/index/tzgg/2.htm"))
        let third = try #require(URL(string: "https://www.wust.edu.cn/index/tzgg/1.htm"))
        var refreshed = false
        let feed = NoticeFeed(source: .campus) { _, url in
            if url == second { return try page([3, 4], at: second, next: third) }
            return try page(refreshed ? [5, 1] : [1, 2], next: second)
        }
        await feed.load(nil, cache: nil)
        await feed.load(second, cache: nil)
        refreshed = true
        await feed.load(nil, cache: nil)
        #expect(feed.rows.map(\.notice.title) == ["通知 5", "通知 1", "通知 2", "通知 3", "通知 4"])
        #expect(feed.next == third)
    }

    @Test func refreshDiscardsLatePage() async throws {
        let second = try #require(URL(string: "https://www.wust.edu.cn/index/tzgg/2.htm"))
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        var first = true
        let feed = NoticeFeed(source: .campus) { _, url in
            if url == nil { return try first ? page([1], next: second) : page([3]) }
            signal.finish()
            for await _ in gate {}
            return try page([2], at: url)
        }
        await feed.load(nil, cache: nil)
        try #require(feed.next == second)
        let oldRequest = Task { await feed.load(second, cache: nil) }
        for await _ in started {}
        first = false
        await feed.load(nil, cache: nil)
        release.finish()
        await oldRequest.value
        #expect(feed.rows.map(\.notice.title) == ["通知 3"])
        #expect(feed.next == nil)
    }
}
