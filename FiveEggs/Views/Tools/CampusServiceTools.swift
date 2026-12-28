import SwiftUI
import WebKit
import WUSTFoundation

struct ShuttleTool: View {
    let campus: CampusSession?
    @State private var refreshID = 0
    @State private var showsPortal = false
    @State private var browserSchedule: CampusShuttleSchedule?
    @Environment(\.campusCache) private var cache

    var body: some View {
        ScrollView {
            Group {
                if let browserSchedule {
                    ShuttleBoard(schedule: browserSchedule)
                } else {
                    CachedToolQuery(key: "shuttle", query: true, load: { _ in
                        try await loadSchedule()
                    }, refreshID: refreshID) { schedule in
                        ShuttleBoard(schedule: schedule)
                    }
                    .environment(\.shuttlePortalPresentation, campus == nil ? nil : $showsPortal)
                }
            }
            .frame(maxWidth: 1040)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .academicPage()
        .navigationTitle("校车时刻")
        .toolbar {
            Button("刷新校车时刻", systemImage: "arrow.clockwise") {
                browserSchedule = nil
                refreshID += 1
            }
            .keyboardShortcut("r", modifiers: .command)
        }
        .sheet(isPresented: $showsPortal) {
            if let campus {
                ShuttlePortalSheet(campus: campus) { schedule in
                    browserSchedule = schedule
                    showsPortal = false
                }
            }
        }
    }

    private func loadSchedule() async throws -> CampusShuttleSchedule {
        guard let campus else { return try ReviewSamples.shuttle() }
        let cached = await cache?.read(CampusShuttleSchedule.self, key: "shuttle", query: true)
        return try await CampusSession.$isManualRefresh.withValue(CampusSession.isManualRefresh || cached == nil) {
            try await campus.fetchShuttleSchedule()
        }
    }
}

private struct ShuttlePortalSheet: View {
    let campus: CampusSession
    let onRead: (CampusShuttleSchedule) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.campusCache) private var cache
    @State private var browser = WebKitBrowserOwner()
    @State private var policy = ShuttlePortalNavigationPolicy()
    @State private var portal: Portal = .primary

    private enum Portal: String, CaseIterable {
        case primary, backup

        var title: LocalizedStringKey { self == .primary ? "原门户" : "新门户" }
        var scheduleURL: URL { self == .primary ? CampusShuttle.scheduleURL : CampusShuttle.backupScheduleURL }

        var loginURL: URL {
            var components = URLComponents(url: scheduleURL, resolvingAgainstBaseURL: false)!
            components.path = "/auth"
            components.fragment = nil
            components.queryItems = [URLQueryItem(name: "service", value: scheduleURL.absoluteString)]
            return components.url!
        }
    }

    var body: some View {
        ViewportNavigationSheet {
            ToolLoginBrowser(webView: browser.webView, url: portal.scheduleURL, loadState: browser.loadState)
                .id(browser.preparation)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    Text("如需登录，请在学校页面完成。班次表加载后会自动返回。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(.bar)
                }
                .navigationTitle("校车门户")
                .fiveEggsSheetTitle()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Picker("门户", selection: $portal) {
                            ForEach(Portal.allCases, id: \.self) { source in
                                Text(source.title).tag(source)
                            }
                        }
                        .pickerStyle(.menu)
                        .disabled(browser.webView == nil)
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("登录门户", systemImage: "person.crop.circle.badge.checkmark") {
                            browser.webView?.load(URLRequest(url: portal.loginURL))
                        }
                        .disabled(browser.webView == nil)
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 550, idealWidth: 740, minHeight: 450, idealHeight: 650)
        #endif
        .task {
            guard browser.webView == nil else { return }
            guard let store = await campus.shuttlePortalDataStore(), !Task.isCancelled else { return }
            ShuttleDiagnostics.record("browser opened")
            browser.prepare {
                let configuration = WKWebViewConfiguration()
                configuration.websiteDataStore = store
                configuration.defaultWebpagePreferences.preferredContentMode = .desktop
                let view = WKWebView(frame: .zero, configuration: configuration)
                view.navigationDelegate = policy
                return view
            }
        }
        .onChange(of: portal) { _, selected in
            browser.load(selected.scheduleURL)
        }
        .task(id: browser.webView == nil ? nil : portal) {
            guard let view = browser.webView else { return }
            await readTimetable(in: view, from: portal)
        }
    }

    private func readTimetable(in view: WKWebView, from selected: Portal) async {
        guard let scheduleRoute = selected.scheduleURL.fragment,
              let portalHost = selected.scheduleURL.host else { return }
        let token = await cache?.state()
        var lastPortalURL: URL?
        var restoredScheduleRoute = false
        while !Task.isCancelled, portal == selected {
            if let url = view.url, !view.isLoading, url.scheme == "https",
               url.host == portalHost, (url.port ?? 443) == 443,
               url.user == nil, url.password == nil {
                // Both portals render the timetable after the document loads.
                let result = try? await view.callAsyncJavaScript(
                    Self.readTimetable, arguments: [
                        "portalOrigin": "https://" + portalHost,
                        "scheduleRoute": scheduleRoute,
                        "mayRestoreRoute": !restoredScheduleRoute && lastPortalURL == url
                    ], in: nil, contentWorld: .defaultClient
                )
                guard !Task.isCancelled, portal == selected else { return }
                if result as? Bool == true {
                    restoredScheduleRoute = true
                    ShuttleDiagnostics.record("browser restored timetable route")
                }
                lastPortalURL = url
                if view.url == url, let html = result as? String,
                   let schedule = try? CampusShuttle.parseRenderedSchedule(html) {
                    ShuttleDiagnostics.record("browser timetable parsed")
                    await cache?.write(schedule, key: "shuttle", query: true, expected: token)
                    guard !Task.isCancelled, portal == selected else { return }
                    onRead(schedule)
                    return
                }
            } else {
                lastPortalURL = nil
            }
            do { try await Task.sleep(for: .seconds(1)) }
            catch { return }
        }
    }

    private static let readTimetable = #"""
        if (window.location.origin !== portalOrigin) return null;
        const headers = ["日期", "起点", "终点", "发车时间", "行车线路"];
        const table = Array.from(document.querySelectorAll("table")).find(item =>
            Array.from(item.rows).some(row =>
                row.cells.length === headers.length && headers.every((header, index) =>
                    row.cells[index].textContent.replace(/\s+/g, "") === header)));
        if (!table) {
            // The portal can finish CAS on its landing page instead of the requested route.
            // Keep any client-side callback parameters on the existing portal document.
            const currentHash = window.location.hash;
            const queryStart = currentHash.indexOf("?");
            const currentRoute = queryStart < 0 ? currentHash : currentHash.slice(0, queryStart);
            const target = "#" + scheduleRoute;
            if (mayRestoreRoute && window.location.pathname === "/" && currentRoute !== target &&
                window.sessionStorage.getItem("userLogin")) {
                window.location.replace(target + (queryStart < 0 ? "" : currentHash.slice(queryStart)));
                return true;
            }
            return null;
        }
        if (table.outerHTML.length > 128000) return null;
        const copy = table.cloneNode(true);
        const title = table.previousElementSibling?.textContent?.trim() || "";
        if (!copy.caption && title.length <= 180 && /通勤车|班车|校车/.test(title))
            copy.createCaption().textContent = title;
        const fragment = document.createElement("div");
        fragment.append(copy);
        const note = table.nextElementSibling?.textContent?.trim() || "";
        if (note.length <= 2000 && /^注\s*[:：]/.test(note)) {
            const paragraph = document.createElement("p");
            paragraph.textContent = note;
            fragment.append(paragraph);
        }
        return fragment.innerHTML;
        """#
}

private final class ShuttlePortalNavigationPolicy: NSObject, WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        switch webView.url?.host {
        case CampusShuttle.scheduleURL.host:
            ShuttleDiagnostics.record("browser original portal loaded")
        case CampusShuttle.backupScheduleURL.host:
            ShuttleDiagnostics.record("browser backup portal loaded")
        case "auth.wust.edu.cn":
            ShuttleDiagnostics.record("browser school authentication loaded")
        case "atrust.wust.edu.cn":
            ShuttleDiagnostics.record("browser aTrust loaded")
        default:
            break
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        ShuttleDiagnostics.record("browser navigation failed: code \(error._code)")
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        ShuttleDiagnostics.record("browser provisional navigation failed: code \(error._code)")
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame != false else { return .allow }
        guard let url = action.request.url, url.scheme == "https", (url.port ?? 443) == 443,
              url.user == nil, url.password == nil, let host = url.host,
              [CampusShuttle.scheduleURL.host, CampusShuttle.backupScheduleURL.host,
               "auth.wust.edu.cn", "atrust.wust.edu.cn"].contains(host) else { return .cancel }
        return .allow
    }
}

struct ShuttleBoard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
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
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
        return layout {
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
                Self.normalized("\(time) \(departure.origin) → \(departure.destination)")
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
