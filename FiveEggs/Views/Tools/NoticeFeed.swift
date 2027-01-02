import Foundation
import Observation
import WUSTFoundation

@MainActor
enum NoticeReader {
    case school(CampusSession)
    case demo

    func read<Value: Sendable>(
        _ url: URL, using operation: @Sendable (URLSession) async throws -> Value
    ) async throws -> Value {
        switch self {
        case .demo:
            return try await operation(.shared)
        case .school(let campus):
            guard url.scheme?.lowercased() == "https", url.port == nil || url.port == 443,
                  NoticeSource.allCases.contains(where: { $0.listURL.host == url.host?.lowercased() })
            else { throw NoticeError.unsupportedURL }
            return try await campus.readNotice(at: url, operation)
        }
    }

    func page(_ source: NoticeSource, at url: URL?) async throws -> NoticePage {
        func fetch() async throws -> NoticePage {
            try await read(url ?? source.listURL) {
                try await NoticeService().fetchPage(source: source, at: url, using: $0)
            }
        }
        if case .school(let campus) = self {
            return try await campus.sharedNoticePage(source: source, page: url, fetch: fetch)
        }
        return try await fetch()
    }

    func detail(_ summary: NoticeSummary) async throws -> NoticeDetail {
        try await read(summary.url) { try await NoticeService().fetchDetail(summary, using: $0) }
    }

    func pdf(_ document: NoticeDocument) async throws -> Data {
        try await read(document.url) { try await NoticeService().fetchPDF(document, using: $0) }
    }
}

@MainActor
@Observable
final class NoticeFeed {
    // Preserve the per-page query encoding used by CachedToolQuery.
    nonisolated private struct Query: Encodable, Sendable {
        let source: NoticeSource
        let url: URL?
    }

    let source: NoticeSource
    private(set) var rows: [NoticeEntry] = []
    private(set) var next: URL?
    private(set) var hasPage = false
    private(set) var refreshing = false
    private(set) var failure: Error?
    var failed: Bool { failure != nil }
    private(set) var showingCache = false
    private var pages: Set<URL> = []
    private var articles: Set<URL> = []
    private var request: UUID?
    private let fetch: (NoticeSource, URL?) async throws -> NoticePage

    init(source: NoticeSource, fetch: @escaping (NoticeSource, URL?) async throws -> NoticePage) {
        self.source = source
        self.fetch = fetch
    }

    func load(_ url: URL?, cache: CampusCache?, onAppearance: Bool = false) async {
        guard !Task.isCancelled else { return }
        if onAppearance && (request != nil || hasPage) { return }
        if let url {
            guard request == nil, url == next else { return }
        }
        let id = UUID()
        request = id
        var trace = AppDebug.Trace("notices.load nextPage=\(url != nil)", id: id)
        defer { trace?.finish() }
        refreshing = url == nil
        failure = nil
        defer {
            if request == id {
                request = nil
                refreshing = false
            }
        }

        let query = Query(source: source, url: url)
        let token = await cache?.state()
        func canPublish() async -> Bool {
            let current = await cache?.state().generation
            guard request == id, !Task.isCancelled else { return false }
            guard current == token?.generation else {
                // A cleared first page has neither content nor a running fetch.
                // Offer an explicit reload instead of leaving a spinner.
                if !hasPage || url != nil { failure = CancellationError() }
                return false
            }
            return true
        }
        let snapshot = await cache?.toolSnapshot(NoticePage.self, key: "notices.page", query: query)
        guard await canPublish() else { return }
        if url == nil, !hasPage, let snapshot {
            accept(snapshot.value, at: nil)
            if onAppearance && snapshot.fresh {
                trace?.result("fresh")
                return
            }
        }
        do {
            let page = try await fetch(source, url)
            guard request == id, !Task.isCancelled else { return }
            await cache?.write(page, key: "notices.page", query: query, expected: token)
            guard await canPublish() else { return }
            accept(page, at: url)
            trace?.result("success")
            if url == nil { showingCache = false }
        } catch {
            trace?.failure(error)
            guard await canPublish() else { return }
            if campusReadCancelled(error) {
                if !hasPage || url != nil { failure = CancellationError() }
                return
            }
            if url != nil, let snapshot {
                accept(snapshot.value, at: url)
                showingCache = true
            } else if url == nil, hasPage {
                showingCache = true
            } else {
                failure = error
            }
        }
    }

    private func accept(_ page: NoticePage, at url: URL?) {
        if url == nil {
            // 已经翻页时，首屏更新不能丢掉后续页面。以 URL 去重并保留分页游标。
            if let second = page.nextPageURL, pages.contains(second), second != page.url {
                var seen = Set<URL>()
                let fresh = page.items.filter { seen.insert($0.url).inserted }
                let tail = rows.map(\.notice).filter { seen.insert($0.url).inserted }
                let merged = fresh + tail
                if merged != rows.map(\.notice) { rows = NoticeEntry.rows(merged) }
                articles = seen
                return
            }
            pages.removeAll()
            articles.removeAll()
        }
        hasPage = true
        pages.insert(url ?? source.listURL)
        pages.insert(page.url)
        let additions = page.items.filter { articles.insert($0.url).inserted }
        if url == nil {
            if additions != rows.map(\.notice) { rows = NoticeEntry.rows(additions) }
        } else {
            rows.append(contentsOf: NoticeEntry.rows(additions, offset: rows.count, after: rows.last?.notice.publishedDate))
        }
        next = page.nextPageURL.flatMap { pages.contains($0) ? nil : $0 }
    }
}
