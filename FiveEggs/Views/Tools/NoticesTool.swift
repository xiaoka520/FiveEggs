import PDFKit
import SwiftUI
import WUSTFoundation

/// NoticeSummary comes from the module boundary. Encoding the wrapper instead
/// of relying on its inferred MainActor Codable conformance keeps the generic
/// cache API value-semantic and Sendable without unsafe annotations.
nonisolated struct EncodableQuery<Value: Encodable & Hashable & Sendable>: Hashable, Encodable, Sendable {
    let value: Value

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.value == rhs.value }

    func hash(into hasher: inout Hasher) { hasher.combine(value) }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

private struct NoticePDF: FiveEggsPlatformView {
    let data: Data

    private func makePlatformView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.document = PDFDocument(data: data)
        return view
    }

    #if os(macOS)
    func makeNSView(context: Context) -> PDFView { makePlatformView(context: context) }
    func updateNSView(_ view: PDFView, context: Context) {}
    #else
    func makeUIView(context: Context) -> PDFView { makePlatformView(context: context) }
    func updateUIView(_ view: PDFView, context: Context) {}
    #endif
}

private extension NoticeSource {
    var tabTitle: LocalizedStringKey {
        switch self {
        case .campus: "校园"
        case .academicAffairs: "教务"
        case .studentAffairs: "学工"
        case .research: "科研"
        case .graduateSchool: "研究生院"
        @unknown default: LocalizedStringKey(name)
        }
    }
}

/// Keep the site's order, including pinned notices. Only month headings are shared.
struct NoticeEntry: Identifiable {
    static let format = Date.FormatStyle(calendar: Calendar(identifier: .gregorian), timeZone: .gmt)
    let id: Int
    let notice: NoticeSummary
    let date: Date?
    let startsMonth: Bool

    static func rows(_ notices: [NoticeSummary], offset: Int = 0, after previousDate: String? = nil) -> [NoticeEntry] {
        let parser = Date.ISO8601FormatStyle().year().month().day()
        return notices.enumerated().map { index, notice in
            let previous = index == 0 ? previousDate : notices[index - 1].publishedDate
            let startsMonth = previous?.prefix(7) != notice.publishedDate.prefix(7)
            return NoticeEntry(id: offset + index, notice: notice, date: try? parser.parse(notice.publishedDate),
                               startsMonth: startsMonth)
        }
    }
}

struct NoticesTool: View {
    let reader: NoticeReader
    @State private var source = NoticeSource.campus
    @State private var refreshID = 0

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                tabs
                ScrollView(.horizontal) { tabs }.scrollIndicators(.hidden)
            }
            .frame(maxWidth: 720)
            .padding(.horizontal, 16)

            NoticeList(reader: reader, source: source, refreshID: refreshID)
                .id(source)
        }
        .academicPage()
        .navigationTitle("学校通知")
        .toolbar {
            Button("刷新通知", systemImage: "arrow.clockwise") { refreshID += 1 }
                .keyboardShortcut("r", modifiers: .command)
        }
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach(NoticeSource.allCases, id: \.self) { source in
                let selected = source == self.source
                Button {
                    self.source = source
                } label: {
                    Text(source.tabTitle)
                        .font(.body.weight(selected ? .bold : .medium))
                        .fixedSize()
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                        .padding(.horizontal, 9)
                        .frame(minWidth: 44, maxWidth: .infinity, minHeight: 46)
                        .overlay(alignment: .bottom) {
                            if selected { Capsule().fill(.tint).frame(width: 24, height: 3) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("通知来源")
    }

}

private struct NoticeList: View {
    let reader: NoticeReader
    @Environment(\.campusCache) private var cache
    @Environment(\.toolReauthenticate) private var reauthenticate
    @Environment(ReviewDemoState.self) private var review: ReviewDemoState?
    @State private var feed: NoticeFeed
    @State private var requestedPage: URL?
    @State private var visibleNotice: URL?
    let refreshID: Int

    init(reader: NoticeReader, source: NoticeSource, refreshID: Int) {
        self.reader = reader
        _feed = State(initialValue: NoticeFeed(source: source, fetch: reader.page))
        self.refreshID = refreshID
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if feed.showingCache && !feed.refreshing {
                    Label("刷新失败，正在显示已保存的通知", systemImage: "wifi.exclamationmark")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if review != nil && feed.rows.isEmpty && (feed.failed || (feed.hasPage && feed.next == nil)) {
                    offlineSample
                }
                ForEach(feed.rows, id: \.notice.url) { entry in
                    VStack(alignment: .leading, spacing: 12) {
                        if entry.startsMonth, let date = entry.date {
                            Text(date, format: NoticeEntry.format.year().month(.wide))
                                .font(.headline)
                                .padding(.leading, 4)
                                .padding(.top, 6)
                        }
                        NoticeCard(reader: reader, entry: entry)
                    }
                }
                footer.frame(maxWidth: .infinity).padding(.vertical, 12)
            }
            .scrollTargetLayout()
            .frame(maxWidth: 720)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition(id: $visibleNotice)
        .task {
            if !feed.hasPage && !feed.failed { await feed.load(nil, cache: cache, onAppearance: true) }
        }
        // The scroll view owns the request so moving the footer offscreen does not cancel it.
        .task(id: requestedPage) {
            guard let url = requestedPage else { return }
            await feed.load(url, cache: cache)
            if requestedPage == url && !Task.isCancelled { requestedPage = nil }
        }
        .refreshable {
            requestedPage = nil
            await CampusSession.$isManualRefresh.withValue(true) { await feed.load(nil, cache: cache) }
        }
        .onChange(of: refreshID) {
            requestedPage = nil
            Task { await CampusSession.$isManualRefresh.withValue(true) { await feed.load(nil, cache: cache) } }
        }
    }

    @ViewBuilder
    private var offlineSample: some View {
        let sample: (String, String) = switch feed.source {
        case .campus: ("图书馆开放时间调整", "本周六阅览室开放时间为 8:00 至 21:00，借还书服务照常开放。")
        case .academicAffairs: ("期末考试安排查询", "请在工具中的考试安排页面核对考试时间、地点及座位号。")
        case .studentAffairs: ("校园志愿服务招募", "本周六上午在图书馆开展图书整理活动，请提前向学院报名。")
        case .research: ("学术交流会报名", "本周五下午在报告厅举办科研方法交流会，欢迎师生参加。")
        case .graduateSchool: ("研究生开题报告安排", "请参加开题的同学于本周五前将材料交至学院办公室。")
        @unknown default: ("校园活动预告", "本周六上午在图书馆举办读书交流会。")
        }
        VStack(alignment: .leading, spacing: 12) {
            Label("未获取到通知，以下为离线示例", systemImage: "wifi.slash").font(.footnote)
            NavigationLink {
                List {
                    Section("演示内容，非学校公告") {
                        Text(sample.0).font(.headline)
                        Text(sample.1)
                    }
                }.navigationTitle("离线示例")
            } label: {
                LabeledContent(sample.0) { Image(systemName: "chevron.right") }
                    .padding().background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
            }.buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var footer: some View {
        if let failure = feed.failure {
            ToolIssueView(error: failure, compact: !feed.rows.isEmpty && !campusReadCancelled(failure), reauthenticate: { reauthenticate() }) {
                Task {
                    await CampusSession.$isManualRefresh.withValue(true) {
                        await feed.load(feed.next, cache: cache)
                    }
                }
            }
            if failure is NoticeError {
                Link("打开原文", destination: feed.next ?? feed.source.listURL)
            }
        } else if feed.refreshing || !feed.hasPage {
            ProgressView("正在获取")
        } else if let next = feed.next {
            ProgressView("正在加载更多通知")
                .onScrollVisibilityChange(threshold: 0.1) { visible in
                    if visible && feed.next == next && !feed.refreshing && !feed.failed { requestedPage = next }
                }
                .id(next)
        } else if feed.rows.isEmpty && review != nil {
            EmptyView()
        } else if feed.rows.isEmpty {
            ContentUnavailableView("暂无通知", systemImage: "newspaper")
        } else {
            Text("没有更多通知了").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct NoticeCard: View {
    let reader: NoticeReader
    let entry: NoticeEntry
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let notice = entry.notice
        let stacked = typeSize.isAccessibilitySize || entry.date == nil
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                             : AnyLayout(HStackLayout(spacing: 14))
        NavigationLink {
            NoticeDetailTool(reader: reader, summary: notice)
        } label: {
            layout {
                if let date = entry.date, !stacked {
                    VStack(spacing: 2) {
                        Text(verbatim: String(notice.publishedDate.suffix(2)))
                            .font(.system(.title2, design: .rounded, weight: .bold))
                            .foregroundStyle(.tint)
                        Text(date, format: NoticeEntry.format.weekday(.abbreviated))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .fixedSize()
                    .frame(minWidth: 36)
                } else if !notice.publishedDate.isEmpty {
                    Text(notice.publishedDate).font(.subheadline).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    Text(notice.title)
                        .font(.body.weight(.medium))
                        .lineSpacing(3)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.forward").font(.caption.bold()).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 15)
            .frame(minHeight: 68)
            .academicCard(padding: 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(AcademicPressableStyle())
        .accessibilityLabel(Text(verbatim: "\(notice.publishedDate)，\(notice.title)"))
        .contextMenu {
            Link("打开原文", destination: notice.url)
            ShareLink(item: notice.url, subject: Text(notice.title))
        }
    }
}

private struct NoticeDetailTool: View {
    #if os(macOS)
    @Environment(\.openURL) private var openURL
    #endif
    let reader: NoticeReader
    let summary: NoticeSummary

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(summary.source.tabTitle)
                        .font(.subheadline.bold()).foregroundStyle(.tint)
                    Text(summary.title)
                        .font(.title2.bold()).lineSpacing(4).textSelection(.enabled)
                    ViewThatFits(in: .horizontal) {
                        HStack { date; Spacer(); original }
                        VStack(alignment: .leading) { date; original }
                    }
                }
                Divider()
                CachedToolQuery(key: "notices.detail", query: EncodableQuery(value: summary), load: {
                    try await reader.detail($0.value)
                }) { detail in
                    if detail.hasText {
                        Text(detail.text)
                            .font(.body).lineSpacing(7)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    ForEach(detail.images.indices, id: \.self) { index in
                        let image = detail.images[index]
                        Link(destination: image.url) {
                            AsyncImage(url: image.url) { phase in
                                switch phase {
                                case .empty:
                                    ProgressView().frame(maxWidth: .infinity, minHeight: 88)
                                case .success(let preview):
                                    preview.resizable().scaledToFit()
                                default:
                                    Label(image.alt ?? String(localized: "打开图片"), systemImage: "photo")
                                }
                            }
                        }
                        .accessibilityLabel(Text(image.alt ?? String(localized: "打开图片")))
                    }
                    if !detail.documents.isEmpty || !detail.attachments.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("附件").font(.headline)
                            ForEach(detail.documents.indices, id: \.self) { index in
                                let document = detail.documents[index]
                                NavigationLink {
                                    CachedToolQuery(key: "notices.pdf", query: document, load: {
                                        try await reader.pdf($0)
                                    }) { data in
                                        NoticePDF(data: data).id(data)
                                    }
                                    .toolbar {
                                        #if os(macOS)
                                        ToolbarItem(placement: .primaryAction) {
                                            Button("打开原文", systemImage: "safari") {
                                                openURL(summary.url)
                                            }
                                            .help("打开原文")
                                        }
                                        #else
                                        original
                                        #endif
                                    }
                                    .navigationTitle("PDF 附件")
                                    .fiveEggsInlineTitle()
                                } label: {
                                    resource(Text("查看 PDF \(index + 1)"), icon: "doc.richtext", arrow: "chevron.forward")
                                }
                                .buttonStyle(AcademicPressableStyle())
                            }
                            links(detail.attachments, icon: "paperclip")
                        }
                    }
                    if !detail.links.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("相关链接").font(.headline)
                            links(detail.links, icon: "link")
                        }
                    }
                    if !detail.hasText && detail.images.isEmpty && detail.documents.isEmpty &&
                        detail.attachments.isEmpty && detail.links.isEmpty {
                        Text("请打开原文查看完整通知。").foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 12)
            .frame(maxWidth: 660, alignment: .leading)
            .padding(.horizontal, 22)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .background(Color.fiveEggsSecondarySystemGroupedBackground)
        .navigationTitle("通知详情")
        .fiveEggsInlineTitle()
        .toolbar { ShareLink(item: summary.url, subject: Text(summary.title)) }
    }

    private var date: some View {
        Text(summary.publishedDate).font(.subheadline).foregroundStyle(.secondary).fixedSize()
    }

    private var original: some View {
        Link(destination: summary.url) {
            Label("打开原文", systemImage: "safari").font(.subheadline.weight(.medium)).fixedSize()
        }
        .frame(minHeight: 44)
    }

    private func links(_ items: [NoticeLink], icon: String) -> some View {
        ForEach(items.indices, id: \.self) { index in
            let item = items[index]
            Link(destination: item.url) {
                resource(Text(item.title.isEmpty ? item.url.lastPathComponent : item.title),
                         icon: icon, arrow: "arrow.up.right")
            }
        }
    }

    private func resource(_ title: Text, icon: String, arrow: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(.tint).frame(width: 22)
            title.font(.callout.weight(.medium)).foregroundStyle(.primary)
                .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: arrow).font(.caption.bold()).foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color.fiveEggsTertiarySystemFill, in: RoundedRectangle(cornerRadius: 13))
        .padding(.top, 6)
    }
}
