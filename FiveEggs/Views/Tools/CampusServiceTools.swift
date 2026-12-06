import SwiftUI
import PDFKit
import WUSTFoundation

struct ShuttleTool: View {
    let campus: CampusSession?
    @State private var refreshID = 0

    var body: some View {
        ScrollView {
            CachedToolQuery(key: "shuttle", query: true, load: { _ in
                try await campus?.request(replay: .readOnly) { try await $0.fetchCampusShuttleSchedule() } ?? ReviewSamples.shuttle()
            }, refreshID: refreshID) { schedule in
                ShuttleBoard(schedule: schedule)
            }
            .frame(maxWidth: 1040)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .academicPage()
        .navigationTitle("校车时刻")
        .toolbar {
            Button("刷新校车时刻", systemImage: "arrow.clockwise") { refreshID += 1 }
                .keyboardShortcut("r", modifiers: .command)
        }
    }
}

struct ShuttleBoard: View {
    let schedule: CampusShuttleSchedule

    private static let semesterNotice = URL(string: "https://www.wust.edu.cn/info/1501/474662.htm")!
    #if os(macOS)
    private let routeMinWidth: CGFloat = 385
    #else
    private let routeMinWidth: CGFloat = 300
    #endif

    var body: some View {
        let timetable = ShuttleDisplay(schedule)
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 7) {
                Text("门户班次表").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(schedule.title).font(.callout).foregroundStyle(.secondary)
                sourceLinks
            }

            if timetable.showsSemesterNotice {
                VStack(alignment: .leading, spacing: 7) {
                    Label("2026–2027 第一学期补充通知", systemImage: "calendar.badge.clock")
                        .font(.headline)
                    Text("第 6 周起，周一至周五（节假日除外）20:35 从黄家湖发车，经洪山至青山。")
                        .foregroundStyle(.secondary)
                    Link("查看学校原公告", destination: Self.semesterNotice).font(.callout)
                }
                .academicCard(glow: .accentColor)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: routeMinWidth), spacing: 16, alignment: .top)], spacing: 16) {
                ForEach(timetable.directions) { direction in
                    directionCard(direction)
                }
            }

            if !timetable.notes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("乘车说明").font(.headline)
                    ForEach(timetable.notes, id: \.self) { note in
                        Text(note).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                .academicCard()
            }
        }
    }

    private var sourceLinks: some View {
        Group {
            Link("打开门户原表", destination: CampusShuttle.scheduleURL)
        }
    }

    private func directionCard(_ direction: ShuttleDisplay.Direction) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(direction.title, systemImage: "bus")
                .font(.headline)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            ForEach(direction.departures, id: \.self) { departure in
                Divider()
                departureRow(departure)
            }
        }
        .academicCard()
        .overlay {
            RoundedRectangle(cornerRadius: 18).strokeBorder(Color.fiveEggsSeparator.opacity(0.35))
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func departureRow(_ departure: CampusShuttleDeparture) -> some View {
        let details = academicText(departure.route)
        if let details {
            DisclosureGroup {
                Text(details)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.vertical, 6)
            } label: {
                departureLabel(departure)
            }
            .accessibilityHint("展开行车线路")
        } else {
            departureLabel(departure)
        }
    }

    private func departureLabel(_ departure: CampusShuttleDeparture) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(ShuttleDisplay.clock(departure.departureTime))
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(.tint)
                .fixedSize()
            if let days = academicText(departure.operatingDays) {
                Text(days).font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ShuttleDisplay {
    struct Direction: Identifiable {
        struct ID: Hashable {
            let origin: String
            let destination: String
        }

        let id: ID
        let departures: [CampusShuttleDeparture]
        var title: String { "\(id.origin) → \(id.destination)" }
    }

    let directions: [Direction]
    let notes: [String]
    let showsSemesterNotice: Bool

    init(_ schedule: CampusShuttleSchedule) {
        let grouped = Dictionary(grouping: Set(schedule.departures)) {
            Direction.ID(origin: $0.origin, destination: $0.destination)
        }
        directions = grouped.map { id, departures in
            Direction(id: id, departures: departures.sorted {
                (Self.clock($0.departureTime), $0.operatingDays, $0.route) <
                (Self.clock($1.departureTime), $1.operatingDays, $1.route)
            })
        }.sorted { $0.title < $1.title }

        let rowLabels = Set(schedule.departures.flatMap { departure in
            [departure.departureTime, Self.clock(departure.departureTime)].map { time in
                Self.normalized("\(time) · \(departure.origin) → \(departure.destination)")
            }
        })
        var seenNotes = Set<String>()
        notes = schedule.notes.compactMap(academicText).filter { note in
            let key = Self.normalized(note)
            return !rowLabels.contains(key) && seenNotes.insert(key).inserted
        }
        let title = Self.normalized(schedule.title)
        showsSemesterNotice = title.contains("2026年") && title.contains("4月28日") &&
            !schedule.departures.contains {
                Self.clock($0.departureTime) == "20:35" && $0.origin.contains("黄家湖")
            }
    }

    static func clock(_ time: String) -> String {
        let normalized = time.replacingOccurrences(of: "：", with: ":")
        let parts = normalized.split(separator: ":")
        guard parts.count == 2, let hour = Int(parts[0]), (0..<24).contains(hour),
              let minute = Int(parts[1]), (0..<60).contains(minute) else { return time }
        return String(format: "%02d:%02d", hour, minute)
    }

    private static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "：", with: ":").filter { !$0.isWhitespace && $0 != "·" }
    }
}

struct NoticesTool: View {
    @State private var source = NoticeSource.campus
    @State private var pageURL: URL?

    nonisolated private struct Query: Hashable, Encodable, Sendable {
        let source: NoticeSource
        let url: URL?
    }

    var body: some View {
        List {
            Picker("通知来源", selection: $source) {
                ForEach(NoticeSource.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            .onChange(of: source) { pageURL = nil }

            CachedToolQuery(key: "notices.page", query: Query(source: source, url: pageURL), load: { query in
                try await NoticeService().fetchPage(source: query.source, at: query.url, using: .shared)
            }) { page in
                ToolRows(items: page.items) { item in
                    NavigationLink {
                        NoticeDetailTool(summary: item)
                    } label: {
                        ToolRow(title: item.title, detail: item.publishedDate)
                    }
                }
                ToolPageLinks(
                    previous: page.previousPageURL.map { url in { pageURL = url } },
                    next: page.nextPageURL.map { url in { pageURL = url } }
                )
            }
        }
        .fiveEggsListBackground()
        .navigationTitle("学校通知")
    }
}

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

private struct NoticeDetailTool: View {
    let summary: NoticeSummary

    var body: some View {
        List {
            Section {
                Text(summary.title).font(.title3.bold())
                Text(summary.publishedDate).foregroundStyle(.secondary)
            }
            CachedToolQuery(key: "notices.detail", query: EncodableQuery(value: summary), load: { try await NoticeService().fetchDetail($0.value, using: .shared) }) { detail in
                if detail.hasText {
                    Section { Text(detail.text).textSelection(.enabled) }
                }
                ForEach(detail.images.indices, id: \.self) { index in
                    let image = detail.images[index]
                    AsyncImage(url: image.url) { phase in
                        if let preview = phase.image {
                            preview.resizable().scaledToFit().accessibilityLabel(image.alt ?? "通知图片")
                        } else {
                            Link(image.alt ?? "打开图片", destination: image.url)
                        }
                    }
                }
                if !detail.documents.isEmpty {
                    Section("PDF") {
                        ForEach(detail.documents.indices, id: \.self) { index in
                            let document = detail.documents[index]
                            NavigationLink("查看 PDF \(index + 1)") {
                                ScrollView {
                                    CachedToolQuery(key: "notices.pdf", query: document, load: { try await NoticeService().fetchPDF($0, using: .shared) }) { data in
                                        NoticePDF(data: data).frame(height: 650)
                                    }
                                }
                                .navigationTitle("PDF 附件")
                            }
                        }
                    }
                }
                if !detail.attachments.isEmpty {
                    Section("附件") { links(detail.attachments) }
                }
                if !detail.links.isEmpty {
                    Section("相关链接") { links(detail.links) }
                }
            }
            Link("打开原文", destination: summary.url)
        }
        .fiveEggsListBackground()
        .navigationTitle("通知详情")
        .fiveEggsInlineTitle()
    }

    private func links(_ links: [NoticeLink]) -> some View {
        ForEach(links.indices, id: \.self) { index in
            Link(links[index].title, destination: links[index].url)
        }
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
