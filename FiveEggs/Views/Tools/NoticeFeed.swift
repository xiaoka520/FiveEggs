import Foundation
import Observation
import WUSTFoundation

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
    private(set) var failed = false
    private(set) var showingCache = false
    private var pages: Set<URL> = []
    private var articles: Set<URL> = []
    private var request: UUID?
    private let fetch: (NoticeSource, URL?) async throws -> NoticePage

    init(source: NoticeSource, fetch: @escaping (NoticeSource, URL?) async throws -> NoticePage = {
        try await NoticeService().fetchPage(source: $0, at: $1, using: .shared)
    }) {
        self.source = source
        self.fetch = fetch
    }

    func load(_ url: URL?, cache: CampusCache?) async {
        if let url {
            guard request == nil, url == next else { return }
        }
        let id = UUID()
        request = id
        refreshing = url == nil
        failed = false
        defer {
            if request == id {
                request = nil
                refreshing = false
            }
        }

        let query = Query(source: source, url: url)
        let token = await cache?.state()
        let cached = await cache?.read(NoticePage.self, key: "notices.page", query: query)
        guard request == id, !Task.isCancelled else { return }
        if url == nil, !hasPage, let cached {
            accept(cached, at: nil)
            showingCache = true
        }
        do {
            let page = try await fetch(source, url)
            guard request == id, !Task.isCancelled else { return }
            await cache?.write(page, key: "notices.page", query: query, expected: token)
            guard request == id, !Task.isCancelled else { return }
            accept(page, at: url)
            if url == nil { showingCache = false }
        } catch {
            guard request == id, !Task.isCancelled else { return }
            if url != nil, let cached {
                accept(cached, at: url)
                showingCache = true
            } else if url == nil, hasPage {
                showingCache = true
            } else {
                failed = true
            }
        }
    }

    private func accept(_ page: NoticePage, at url: URL?) {
        if url == nil {
            rows.removeAll()
            pages.removeAll()
            articles.removeAll()
        }
        hasPage = true
        pages.insert(url ?? source.listURL)
        pages.insert(page.url)
        let additions = page.items.filter { articles.insert($0.url).inserted }
        rows.append(contentsOf: NoticeEntry.rows(additions, offset: rows.count, after: rows.last?.notice.publishedDate))
        next = page.nextPageURL.flatMap { pages.contains($0) ? nil : $0 }
    }
}
