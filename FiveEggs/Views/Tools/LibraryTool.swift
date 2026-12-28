import WebKit
import SwiftUI
import WUSTFoundation

// MARK: - 首页

struct LibraryTool: View {
    let campus: CampusSession?
    @State private var attempt = 0

    var body: some View {
        FiveEggsGroupedPage {
            ToolQuery(query: true, load: { _ in
                try await campus?.libraryRequest { try await $0.ensureLibrarySession() } ?? ReviewSamples.libraryStatistics()
            }, restore: { _ in
                await campus?.cache.read(LibraryStatistics.self, key: "library.statistics", query: true)
            }, store: { _, stats, token in
                await campus?.cache.write(stats, key: "library.statistics", query: true, expected: token)
            }, cacheState: { await campus?.cache.state() }, refreshID: attempt,
               content: { overview($0) }, loadingContent: { stats, _ in overview(stats) })
        }
        .navigationTitle("图书馆")
        .refreshable { attempt += 1 }
        #if os(macOS)
        .toolbar {
            Button("刷新图书馆", systemImage: "arrow.clockwise") { attempt += 1 }
                .keyboardShortcut("r", modifiers: .command)
                .help("刷新借阅和到期信息")
        }
        #endif
    }

    @ViewBuilder private func overview(_ stats: LibraryStatistics?) -> some View {
        Section {
            LibraryOverview(loanCount: stats?.loanCount, expireCount: stats?.expireCount, fineSum: stats?.fineSum)
        }
        if let stats {
            if (stats.loanCount ?? 0) > 0 {
                LibraryLoanPreview(campus: campus, totalCount: stats.loanCount, refresh: attempt)
            }
            services(stats)
        }
    }

    private func services(_ stats: LibraryStatistics) -> some View {
        Section("读者服务") {
            NavigationLink {
                LibraryLoansPage(campus: campus, kind: .current)
            } label: {
                LibraryServiceRow(title: String(localized: "当前借阅"), systemImage: "books.vertical", value: libraryCount(stats.loanCount))
            }
            NavigationLink {
                LibraryLoansPage(campus: campus, kind: .dueSoon)
            } label: {
                LibraryServiceRow(title: String(localized: "即将到期"), systemImage: "clock", value: libraryCount(stats.expireCount),
                                  valueTone: (stats.expireCount ?? 0) > 0 ? .orange : .secondary)
            }
            NavigationLink {
                LibraryPages(title: String(localized: "预约与请求"), emptyTitle: String(localized: "没有预约或请求"), emptySymbol: "bookmark", cacheKey: "library.requests", load: { page in
                    try await campus?.libraryRequest { try await $0.fetchLibraryRequests(page: page, pageSize: 20) } ?? ReviewSamples.page(page, items: [["title": .string(String(localized: "计算机网络"))]])
                }) { LibraryRecordRow(record: $0, fallbackTitle: String(localized: "预约记录")) }
            } label: {
                LibraryServiceRow(title: String(localized: "预约与请求"), systemImage: "bookmark", value: libraryCount(stats.requestCount))
            }
            NavigationLink {
                LibraryPages(title: String(localized: "欠费与违章"), emptyTitle: String(localized: "没有欠费或违章记录"), emptySymbol: "checkmark.seal", cacheKey: "library.fines", load: { page in
                    try await campus?.libraryRequest { try await $0.fetchLibraryFines(page: page, pageSize: 20) } ?? ReviewSamples.page(page, items: [])
                }) { LibraryRecordRow(record: $0, fallbackTitle: String(localized: "欠费记录")) }
            } label: {
                LibraryServiceRow(title: String(localized: "欠费与违章"), systemImage: "yensign", value: libraryMoney(stats.fineSum),
                                  valueTone: (stats.fineSum ?? 0) > 0 ? .red : .secondary)
            }
            NavigationLink {
                LibraryBooklists(campus: campus)
            } label: {
                LibraryServiceRow(title: String(localized: "我的书单"), systemImage: "list.bullet.rectangle", value: libraryCount(stats.booklistCount))
            }
        }
    }
}

private struct LibraryOverview: View {
    let loanCount: Int?
    let expireCount: Int?
    let fineSum: Decimal?

    @ScaledMetric(relativeTo: .largeTitle) private var numberSize: CGFloat = 56

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(libraryCount(loanCount)).rollingValue()
                    .font(.system(size: numberSize, weight: .bold, design: .rounded))
                Text("本在借")
                    .font(.title3.weight(.medium))
            }
            VStack(alignment: .leading, spacing: 6) {
                if let expireCount, expireCount > 0 {
                    Label { Text("\(expireCount) 本即将到期").rollingValue() } icon: { Image(systemName: "clock.badge.exclamationmark") }
                        .foregroundStyle(.orange)
                } else if expireCount != nil {
                    Label("近期没有要还的书", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                }
                if let fineSum, fineSum > 0 {
                    Label { Text("欠费 \(libraryMoney(fineSum))").rollingValue() } icon: { Image(systemName: "yensign.circle") }
                        .foregroundStyle(.red)
                }
            }
            .font(.subheadline.weight(.medium))
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// 首页直接列出最早到期的几本，免去再点一层
private struct LibraryLoanPreview: View {
    let campus: CampusSession?
    let totalCount: Int?
    let refresh: Int

    var body: some View {
        Section {
            ToolQuery(query: true, load: { _ in
                try await campus?.libraryRequest { try await $0.fetchLibraryCurrentLoans(page: 1, pageSize: 20) } ?? ReviewSamples.loans(1)
            }, restore: { _ in
                await campus?.cache.read(LibraryPage<LibraryLoan>.self, key: "library.loans", query: LibraryPageQuery(page: 1))
            }, store: { _, page, token in
                await campus?.cache.write(page, key: "library.loans", query: LibraryPageQuery(page: 1), expected: token)
            }, cacheState: { await campus?.cache.state() }, refreshID: refresh) { page in
                let loans = page.items.enumerated()
                    .map { LibraryLoanInfo(id: $0.offset, title: $0.element.title, author: $0.element.author,
                                           location: $0.element.location, due: $0.element.dueDate.map { "\($0)" }) }
                    .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
                let total = max(totalCount ?? 0, loans.count)
                if loans.isEmpty {
                    Text("目前没有在借的书")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(loans.prefix(4))) { loan in
                        LibraryLoanRow(loan: loan)
                    }
                    if total > 4 {
                        NavigationLink {
                            LibraryLoansPage(campus: campus, kind: .current)
                        } label: {
                            Text("查看全部 \(total) 本").rollingValue()
                        }
                    }
                }
            }
        } header: {
            Text("在借图书")
        }
    }
}

private struct LibraryServiceRow: View {
    @Environment(\.appPalette) private var palette
    let title: String
    let systemImage: String
    let value: String
    var valueTone: Color = .secondary

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(palette.buttonFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text(title)
            Spacer(minLength: 8)
            Text(value).rollingValue()
                .foregroundStyle(valueTone)
        }
    }
}

// MARK: - 借阅

private nonisolated enum LibraryLoanKind: Sendable {
    case current, dueSoon
}

private struct LibraryLoansPage: View {
    let campus: CampusSession?
    let kind: LibraryLoanKind

    var body: some View {
        LibraryPages(
            title: kind == .current ? String(localized: "当前借阅") : String(localized: "即将到期"),
            emptyTitle: kind == .current ? String(localized: "没有在借的书") : String(localized: "近期没有要还的书"),
            emptySymbol: kind == .current ? "books.vertical" : "checkmark.circle",
            cacheKey: kind == .current ? "library.loans" : "library.due-soon",
            load: { page in
                try await campus?.libraryRequest { [kind] client in
                    if kind == .dueSoon { return try await client.fetchLibraryOverdueSoon(page: page, pageSize: 20) }
                    return try await client.fetchLibraryCurrentLoans(page: page, pageSize: 20)
                } ?? ReviewSamples.loans(page)
            }
        ) { loan in
            LibraryLoanRow(loan: LibraryLoanInfo(title: loan.title, author: loan.author, location: loan.location,
                                                 due: loan.dueDate.map { "\($0)" }))
        }
    }
}

private struct LibraryLoanInfo: Identifiable {
    let id: Int
    let title: String
    let author: String?
    let location: String?
    let dueText: String?
    let dueDate: Date?

    init(id: Int = 0, title: String?, author: String?, location: String?, due: String?) {
        let dueText = libraryText(due)
        self.id = id
        self.title = libraryText(title) ?? String(localized: "未命名图书")
        self.author = libraryText(author)
        self.location = libraryText(location)
        self.dueText = dueText
        self.dueDate = dueText.flatMap { LibraryDates.parse($0) }
    }
}

private struct LibraryLoanRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let loan: LibraryLoanInfo

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 4) {
                Text(loan.title)
                    .font(.body.weight(.medium))
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                LibraryMetaRow(items: [loan.author, loan.location].compactMap { $0 })
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            LibraryDueBadge(date: loan.dueDate, raw: loan.dueText)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// 剩余天数是主信息，日期是辅助；超期和三天内标红，一周内标橙
private struct LibraryDueBadge: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let date: Date?
    let raw: String?

    var body: some View {
        if let date {
            let status = LibraryDates.countdown(LibraryDates.daysUntil(date))
            VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                Text(status.text)
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(AcademicInk(tint: status.tone))
                Text("\(LibraryDates.shortText(date)) 应还")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else if let raw {
            Text("应还 \(raw)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}

// MARK: - 分页列表

private nonisolated struct LibraryPageQuery: Hashable, Encodable, Sendable {
    let page: Int
    var booklistID: String? = nil
}

private struct LibraryPages<Item: Codable & Hashable & Sendable, Row: View, Header: View>: View {
    let title: String
    let emptyTitle: String
    let emptySymbol: String
    let cacheKey: String
    var booklistID: String? = nil
    let load: (Int) async throws -> LibraryPage<Item>
    @ViewBuilder let row: (Item) -> Row
    @ViewBuilder let header: () -> Header
    @State private var page = 1

    var body: some View {
        FiveEggsGroupedPage {
            header()
            CachedToolQuery(key: cacheKey, query: LibraryPageQuery(page: page, booklistID: booklistID), load: {
                try await load($0.page)
            }) { data in
                if data.items.isEmpty && page == 1 {
                    ContentUnavailableView(emptyTitle, systemImage: emptySymbol)
                        .listRowBackground(Color.clear)
                } else {
                    Section {
                        ToolRows(items: data.items, row: row)
                    } header: {
                        if let total = libraryOptional(data.totalItems) {
                            Text("共 \(total) 条").rollingValue()
                        }
                    } footer: {
                        if data.totalPages > 1 {
                            Text("第 \(page) / \(data.totalPages) 页").rollingValue()
                        }
                    }
                    ToolPageLinks(previous: page > 1 ? { page -= 1 } : nil,
                                  next: page < data.totalPages ? { page += 1 } : nil)
                }
            }
        }
        .navigationTitle(title)
    }
}

private extension LibraryPages where Header == EmptyView {
    init(title: String, emptyTitle: String, emptySymbol: String, cacheKey: String,
         load: @escaping (Int) async throws -> LibraryPage<Item>, @ViewBuilder row: @escaping (Item) -> Row) {
        self.init(title: title, emptyTitle: emptyTitle, emptySymbol: emptySymbol, cacheKey: cacheKey, load: load, row: row, header: { EmptyView() })
    }
}

// MARK: - 书单

private struct LibraryBooklists: View {
    let campus: CampusSession?

    var body: some View {
        FiveEggsGroupedPage {
            CachedToolQuery(key: "library.booklists", query: true, load: { _ in try await campus?.libraryRequest { try await $0.fetchLibraryBooklists() } ?? [ReviewSamples.booklist()] }) { lists in
                if lists.isEmpty {
                    ContentUnavailableView("还没有书单", systemImage: "list.bullet.rectangle")
                        .listRowBackground(Color.clear)
                } else {
                    Section {
                        ToolRows(items: lists) { list in
                            if let id = list.id {
                                NavigationLink {
                                    LibraryPages(title: libraryText(list.name) ?? String(localized: "书单"), emptyTitle: String(localized: "书单里还没有书"), emptySymbol: "book.closed", cacheKey: "library.booklist-books", booklistID: id, load: { page in
                                        try await campus?.libraryRequest { try await $0.fetchLibraryBooklistBooks(id: id, page: page, pageSize: 20) } ?? ReviewSamples.page(page, items: [["title": .string(String(localized: "算法导论"))]])
                                    }, row: { LibraryRecordRow(record: $0, fallbackTitle: String(localized: "图书")) }) {
                                        Section {
                                            CachedToolQuery(key: "library.booklist-info", query: id, load: { id in
                                                try await campus?.libraryRequest { try await $0.fetchLibraryBooklistInfo(id: id) } ?? ReviewSamples.booklist()
                                            }) { info in
                                                LibraryBooklistHeader(name: libraryText(info.name) ?? String(localized: "书单"), description: libraryText(info.description))
                                            }
                                        }
                                    }
                                } label: {
                                    LibraryBooklistRow(name: libraryText(list.name) ?? String(localized: "未命名书单"), description: libraryText(list.description))
                                }
                            } else {
                                LibraryBooklistRow(name: libraryText(list.name) ?? String(localized: "未命名书单"), description: libraryText(list.description))
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("我的书单")
    }
}

private struct LibraryBooklistRow: View {
    let name: String
    let description: String?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "text.book.closed")
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .font(.body.weight(.medium))
                if let description {
                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

private struct LibraryBooklistHeader: View {
    let name: String
    let description: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name)
                .font(.title3.weight(.semibold))
            if let description {
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 通用记录（预约、欠费、书单书目）

private struct LibraryRecordRow: View {
    let record: LibraryRecord
    var fallbackTitle = String(localized: "记录")

    var body: some View {
        let summary = LibraryRecordSummary(record, fallbackTitle: fallbackTitle)
        NavigationLink {
            LibraryRecordDetail(summary: summary)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(summary.title)
                    .font(.body.weight(.medium))
                    .lineLimit(2)
                if let subtitle = summary.subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if !summary.highlights.isEmpty {
                    HStack(spacing: 12) {
                        ForEach(summary.highlights) { field in
                            HStack(spacing: 4) {
                                Text(field.label).foregroundStyle(.tertiary)
                                Text(field.value).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .font(.caption)
                    .lineLimit(1)
                }
            }
            .padding(.vertical, 2)
        }
    }
}

private struct LibraryRecordDetail: View {
    let summary: LibraryRecordSummary

    var body: some View {
        FiveEggsGroupedPage {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(summary.title)
                        .font(.title3.weight(.semibold))
                    if let subtitle = summary.subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            if !summary.known.isEmpty {
                Section("详细信息") {
                    ForEach(summary.known) { field in
                        LabeledContent(field.label) {
                            Text(field.value)
                                .multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            if !summary.others.isEmpty {
                Section {
                    ForEach(summary.others) { field in
                        LabeledContent(field.label) {
                            Text(field.value)
                                .multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                        }
                    }
                } header: {
                    Text("其他字段")
                } footer: {
                    Text("字段名保留图书馆接口原文。")
                }
            }
        }
        .navigationTitle("详情")
        .fiveEggsInlineTitle()
    }
}

private struct LibraryLabeledField: Identifiable {
    let id: String
    let label: String
    let value: String
    let rank: Int
    let highlight: Bool
}

/// 把 LibraryRecord 展平成“字段路径 → 文本”，再按已知字段名配上中文标签
private struct LibraryRecordSummary {
    let title: String
    let subtitle: String?
    let highlights: [LibraryLabeledField]
    let known: [LibraryLabeledField]
    let others: [LibraryLabeledField]

    private struct Field {
        let path: String
        let value: String
    }

    init(_ record: LibraryRecord, fallbackTitle: String) {
        var fields: [Field] = []
        for key in record.keys.sorted() {
            guard let value = record[key] else { continue }
            fields += Self.flatten(value, path: key)
        }

        let titleField = Self.first(in: fields, keys: ["title", "bookname", "booktitle", "titleproper", "itemtitle", "name", "barcode"])
        let subtitleField = Self.first(in: fields, keys: ["author", "authors", "responsibility", "creator", "bookauthor"])
        let used = Set([titleField?.path, subtitleField?.path].compactMap { $0 })

        var known: [LibraryLabeledField] = []
        var others: [LibraryLabeledField] = []
        for field in fields where !used.contains(field.path) {
            if let match = LibraryFieldCatalog.lookup(field.path) {
                known.append(LibraryLabeledField(id: field.path, label: match.label, value: field.value,
                                                 rank: match.rank, highlight: match.highlight))
            } else {
                others.append(LibraryLabeledField(id: field.path, label: field.path, value: field.value,
                                                  rank: .max, highlight: false))
            }
        }
        known.sort { ($0.rank, $0.id) < ($1.rank, $1.id) }

        title = titleField?.value ?? fallbackTitle
        subtitle = subtitleField?.value
        highlights = Array(known.filter { $0.highlight }.prefix(2))
        self.known = known
        self.others = others
    }

    private static func first(in fields: [Field], keys: [String]) -> Field? {
        for key in keys {
            if let field = fields.first(where: { LibraryFieldCatalog.lastKey($0.path) == key }) { return field }
        }
        return nil
    }

    private static func flatten(_ value: LibraryJSONValue, path: String) -> [Field] {
        switch value {
        case .null:
            return []
        case .string(let text):
            return scalarText(text, path: path).map { [Field(path: path, value: $0)] } ?? []
        case .integer(let number):
            return [Field(path: path, value: integerText(number, path: path))]
        case .number(let number):
            return [Field(path: path, value: number.formatted())]
        case .bool(let flag):
            return [Field(path: path, value: flag ? "是" : "否")]
        case .array, .object:
            guard let data = try? JSONEncoder().encode(value),
                  let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return [] }
            return flattenJSON(object, path: path, depth: 1)
        }
    }

    /// 嵌套对象展开成 “a.b”，标量数组合并成一行，过深的部分保留紧凑 JSON
    private static func flattenJSON(_ object: Any, path: String, depth: Int) -> [Field] {
        if let dictionary = object as? [String: Any] {
            guard depth <= 3 else { return compactJSON(object).map { [Field(path: path, value: $0)] } ?? [] }
            return dictionary.keys.sorted().flatMap { key in
                flattenJSON(dictionary[key] ?? NSNull(), path: "\(path).\(key)", depth: depth + 1)
            }
        }
        if let array = object as? [Any] {
            let scalars = array.compactMap { anyText($0, path: path) }
            if scalars.count == array.count {
                return scalars.isEmpty ? [] : [Field(path: path, value: scalars.joined(separator: "、"))]
            }
            guard depth <= 3 else { return compactJSON(object).map { [Field(path: path, value: $0)] } ?? [] }
            return array.enumerated().flatMap { element in
                flattenJSON(element.element, path: "\(path)[\(element.offset + 1)]", depth: depth + 1)
            }
        }
        return anyText(object, path: path).map { [Field(path: path, value: $0)] } ?? []
    }

    private static func anyText(_ value: Any, path: String) -> String? {
        if value is NSNull || value is [String: Any] || value is [Any] { return nil }
        if let text = value as? String { return scalarText(text, path: path) }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "是" : "否" }
            if LibraryFieldCatalog.looksLikeDate(path), let date = LibraryDates.epoch(number.doubleValue) {
                return LibraryDates.fullText(date)
            }
            return number.stringValue
        }
        return "\(value)"
    }

    private static func scalarText(_ text: String, path: String) -> String? {
        guard let trimmed = libraryText(text) else { return nil }
        if LibraryFieldCatalog.looksLikeDate(path), let date = LibraryDates.parse(trimmed) {
            return LibraryDates.fullText(date)
        }
        return trimmed
    }

    private static func integerText<Number: BinaryInteger>(_ number: Number, path: String) -> String {
        if LibraryFieldCatalog.looksLikeDate(path), let date = LibraryDates.epoch(Double(number)) {
            return LibraryDates.fullText(date)
        }
        return String(number)
    }

    private static func compactJSON(_ object: Any) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// 常见 OPAC 字段名到中文标签的对照。采集样本里这几类条目都是空数组，字段名按常见命名推测；
/// 对不上的字段会原样出现在“其他字段”里，不会丢失
private enum LibraryFieldCatalog {
    private static let table: [(label: String, highlight: Bool, keys: [String])] = [
        (String(localized: "题名"), false, ["title", "bookname", "booktitle", "titleproper", "itemtitle", "docname"]),
        (String(localized: "著者"), false, ["author", "authors", "responsibility", "creator", "bookauthor"]),
        (String(localized: "应还日期"), true, ["duedate", "normreturndate", "shouldreturndate", "duetime"]),
        (String(localized: "状态"), true, ["status", "statusname", "statusdesc", "state", "processstatus", "requeststatus", "requestflagstatus"]),
        (String(localized: "金额"), true, ["finesum", "fine", "fineamount", "amount", "money", "fee", "owe", "owemoney"]),
        (String(localized: "类型"), true, ["finetype", "violationtype", "violationname", "reason", "type", "typename"]),
        (String(localized: "截止日期"), true, ["expiredate", "expiretime", "expirydate", "pickupdeadline", "holdenddate", "deadline"]),
        (String(localized: "申请时间"), true, ["requestdate", "requesttime", "createtime", "createdate", "createdat", "applytime", "applydate"]),
        (String(localized: "借出日期"), true, ["loandate", "loantime", "borrowdate", "borrowtime"]),
        (String(localized: "归还日期"), true, ["returndate", "returntime"]),
        (String(localized: "地点"), true, ["location", "locationname", "libname", "library", "campus", "pickuplocation", "pickuplocationname", "pickuplibrary"]),
        (String(localized: "索书号"), false, ["callno", "callnumber", "searchcode", "indexno"]),
        (String(localized: "条码号"), false, ["barcode", "itembarcode"]),
        ("ISBN", false, ["isbn"]),
        (String(localized: "出版社"), false, ["publisher", "press", "pubname"]),
        (String(localized: "出版年"), false, ["pubyear", "publishyear", "pubdate", "publishdate"]),
        (String(localized: "名称"), false, ["name"]),
        (String(localized: "定价"), false, ["price"]),
        (String(localized: "备注"), false, ["remark", "remarks", "note", "notes", "memo", "comment", "description"]),
    ]

    private static let index: [String: (rank: Int, label: String, highlight: Bool)] = {
        var result: [String: (rank: Int, label: String, highlight: Bool)] = [:]
        for (rank, row) in LibraryFieldCatalog.table.enumerated() {
            for key in row.keys where result[key] == nil {
                result[key] = (rank, row.label, row.highlight)
            }
        }
        return result
    }()

    static func lookup(_ path: String) -> (rank: Int, label: String, highlight: Bool)? {
        index[lastKey(path)]
    }

    static func lastKey(_ path: String) -> String {
        var key = path.split(separator: ".").last.map { String($0) } ?? path
        if let bracket = key.firstIndex(of: "[") { key = String(key[..<bracket]) }
        return key.lowercased()
    }

    static func looksLikeDate(_ path: String) -> Bool {
        let key = lastKey(path)
        return key.contains("date") || key.contains("time") || key.contains("deadline")
    }
}

// MARK: - 日期

private enum LibraryDates {
    static let timeZone = TimeZone(identifier: "Asia/Shanghai")!

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = LibraryDates.timeZone
        return calendar
    }()

    private static let formatters: [DateFormatter] = [
        "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd",
        "yyyy/MM/dd HH:mm:ss", "yyyy/MM/dd", "yyyyMMdd", "yyyy-MM-dd HH:mm:ss Z",
    ].map { format in
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = LibraryDates.timeZone
        formatter.dateFormat = format
        return formatter
    }

    /// 支持常见日期字符串与 10/13 位时间戳
    static func parse(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 10, trimmed.allSatisfy(\.isNumber), let number = Double(trimmed) {
            return epoch(number)
        }
        for formatter in formatters {
            if let date = formatter.date(from: trimmed) { return date }
        }
        return ISO8601DateFormatter().date(from: trimmed)
    }

    static func epoch(_ value: Double) -> Date? {
        if value >= 1e12 && value < 1e13 { return Date(timeIntervalSince1970: value / 1000) }
        if value >= 1e9 && value < 1e10 { return Date(timeIntervalSince1970: value) }
        return nil
    }

    static func daysUntil(_ date: Date, from now: Date = .now) -> Int {
        let start = calendar.startOfDay(for: now)
        let end = calendar.startOfDay(for: date)
        return calendar.dateComponents([.day], from: start, to: end).day ?? 0
    }

    static func countdown(_ days: Int) -> (text: String, tone: Color) {
        switch days {
        case ..<0: return (String(localized: "已超期 \(-days) 天"), .red)
        case 0: return (String(localized: "今天到期"), .red)
        case 1...3: return (String(localized: "还剩 \(days) 天"), .red)
        case 4...7: return (String(localized: "还剩 \(days) 天"), .orange)
        default: return (String(localized: "还剩 \(days) 天"), .secondary)
        }
    }

    /// 同一年只显示月日
    static func shortText(_ date: Date) -> String {
        var style = Date.FormatStyle.dateTime.month().day()
        if calendar.component(.year, from: date) != calendar.component(.year, from: .now) {
            style = style.year()
        }
        style.timeZone = timeZone
        return date.formatted(style)
    }

    /// 零点的时间只显示日期
    static func fullText(_ date: Date) -> String {
        var style = Date.FormatStyle.dateTime.year().month().day()
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        if parts.hour != 0 || parts.minute != 0 {
            style = style.hour().minute()
        }
        style.timeZone = timeZone
        return date.formatted(style)
    }
}

// MARK: - 小工具

/// 一行小字附属信息，用间距分隔
private struct LibraryMetaRow: View {
    let items: [String]

    var body: some View {
        AcademicMetaRow(items: items)
    }
}

/// 去掉首尾空白，空串视为 nil；String 与 String? 都能直接传入
private func libraryText(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
    return trimmed
}

/// 把可能是非可选的值统一提升为可选，便于 if-let
private func libraryOptional<Value>(_ value: Value?) -> Value? { value }

private func libraryCount(_ value: Int?) -> String {
    value.map { String($0) } ?? "—"
}

private func libraryMoney(_ value: Decimal?) -> String {
    value.map { $0.formatted(.currency(code: "CNY")) } ?? "—"
}

// MARK: - 图书馆网页登录

struct LibraryLoginSheet: View {
    let campus: CampusSession
    let verified: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var browser = WebKitBrowserOwner()
    @State private var navigation = LibraryLoginNavigation()
    @State private var failure: LocalizedStringKey?

    var body: some View {
        ViewportNavigationSheet {
            VStack(spacing: 0) {
                if let failure = failure ?? navigation.failure {
                    ContentUnavailableView("图书馆验证未完成", systemImage: "books.vertical",
                                           description: Text(failure))
                } else {
                    ToolLoginBrowser(webView: browser.webView, url: LibraryAuthentication.loginURL,
                                     loadState: browser.loadState)
                        .id(browser.preparation)
                        .disabled(navigation.checking)
                        .overlay {
                            if navigation.checking {
                                ProgressView("正在核对学号和借阅信息")
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(.background)
                            }
                        }
                }
            }
            .navigationTitle("登录图书馆")
            .fiveEggsSheetTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 550, idealWidth: 740, minHeight: 450, idealHeight: 650)
        #endif
        .task {
            guard browser.webView == nil, let store = await campus.schoolLoginDataStore(),
                  !Task.isCancelled else { return }
            browser.prepare {
                let view = WebKitLifecycle.makeNonPersistentWebView(dataStore: store)
                view.navigationDelegate = navigation
                return view
            }
        }
        .task(id: navigation.ready) {
            guard navigation.ready, let view = browser.webView else { return }
            do {
                try await campus.completeLibraryLogin(in: view)
                try Task.checkCancellation()
                verified()
            } catch is CancellationError {
                return
            } catch WUSTLoginClientError.studentIDMismatch {
                failure = "登录的学号与当前账号不一致，未载入借阅信息。"
            } catch LibraryError.ssoFailed(let reason) {
                failure = reason.libraryMessage
            } catch AuthServerCredentialError.accountFrozen {
                failure = "学校账号已冻结或锁定，请按学校统一认证页面的提示处理。"
            } catch LibraryError.authenticationRequired {
                failure = "已核对学号，但图书馆未确认登录。请稍后再试。"
            } catch is LibraryError {
                failure = "已核对学号，但暂时无法读取借阅信息。"
            } catch {
                failure = "无法核对当前学号，未载入借阅信息。"
            }
        }
        .onDisappear { browser.webView?.stopLoading() }
    }
}

@MainActor @Observable
private final class LibraryLoginNavigation: NSObject, WKNavigationDelegate {
    private(set) var checking = false
    private(set) var ready = false
    private(set) var failure: LocalizedStringKey?

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame != false else { return .allow }
        guard !ready, failure == nil else { return .cancel }
        guard let url = action.request.url, url.scheme == "https", (url.port ?? 443) == 443,
              url.user == nil, url.password == nil, let host = url.host,
              ["libsys.wust.edu.cn", "auth.wust.edu.cn", "atrust.wust.edu.cn", "bkjx.wust.edu.cn"].contains(host)
        else {
            failure = "图书馆登录跳转未完成，请关闭后重试。"
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let url = webView.url, !ready, failure == nil else { return }
        if !checking, url.host == LibraryAuthentication.serviceURL.host {
            // Use the same browser for a single SSO identity check. Never ask for a
            // different account or repeat the reader login if that check fails.
            checking = true
            webView.load(URLRequest(url: UndergraduateWebLogin.url))
        } else if checking {
            if url.host == UndergraduateWebLogin.entryURL.host, url.path.hasPrefix("/jsxsd") {
                ready = true
            } else {
                failure = "无法核对当前学号，未载入借阅信息。"
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        if (error as? URLError)?.code != .cancelled { failure = "图书馆登录跳转未完成，请关闭后重试。" }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        self.webView(webView, didFail: navigation, withError: error)
    }
}

extension LibrarySSOFailure {
    var libraryMessage: LocalizedStringKey {
        switch self {
        case .loginForm: "学校统一认证返回了登录表单，请在学校页面登录图书馆。"
        case .secondaryVerification: "学校要求二次验证，请在学校页面完成。"
        case .gatewayVerification: "学校要求网关验证，请在学校页面完成。"
        case .unrecognizedPage: "统一认证返回了无法识别的页面。"
        case .httpStatus(let status): "图书馆认证请求返回 HTTP \(status)。"
        case .missingLibrarySession: "已跳回图书馆，但未建立读者会话。"
        case .statisticsRejected: "图书馆未接受当前会话，无法读取借阅统计。"
        case .queryRejected: "借阅统计验证成功，但图书馆拒绝了后续查询。"
        }
    }
}
