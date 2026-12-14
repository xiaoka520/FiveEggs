import OSLog
import SwiftUI
import WUSTFoundation

struct CampusToolsView: View {
    enum Destination: Hashable {
        case exams
        case laundry
        #if os(iOS)
        case scanLaundry(UUID)
        #endif
    }

    let campus: CampusSession?
    let onReauthenticate: @MainActor @Sendable () -> Void
    let laundry: LaundrySession
    var isDemo = false
    @Binding var destination: Destination?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if campus != nil || isDemo {
                        toolSection("教务") {
                            tool("课程成绩", icon: "chart.bar.doc.horizontal", group: .academic) { GradesTool(campus: campus) }
                            tool("考试安排", icon: "calendar.badge.clock", group: .academic) { ExamsTool(campus: campus) }
                            tool("学分进度", icon: "chart.pie", group: .academic) { CreditsTool(campus: campus) }
                            tool("培养方案", icon: "list.bullet.rectangle", group: .academic) { TrainingPlanTool(campus: campus) }
                            tool("第二课堂", icon: "star.bubble", group: .academic) { SecondClassTool(campus: campus) }
                        }

                        toolSection("校园服务") {
                        if CampusFeatures.campusShuttle {
                            tool("校车时刻", icon: "bus", group: .services) { ShuttleTool(campus: campus) }
                        }
                        tool("图书馆", icon: "books.vertical", group: .services) { LibraryTool(campus: campus) }
                        }
                    } else {
                        signInCard
                    }

                    toolSection("校园生活") {
                        if CampusFeatures.schoolNotices {
                            tool("学校通知", icon: "newspaper", group: .life) { NoticesTool() }
                        }
                        tool("饮水洗衣", icon: "washer", group: .life) { if isDemo { demoLaundry } else { LaundryTool(session: laundry) } }
                    }
                }
                #if os(macOS)
                .frame(maxWidth: 1080, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 20)
                #else
                .frame(maxWidth: 850, alignment: .leading)
                .padding(.horizontal)
                .padding(.top, 4)
                #endif
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)
            }
            .background(AppPaletteBackground())
            .navigationTitle("工具")
            .navigationDestination(item: $destination) { destination in
                switch destination {
                case .exams:
                    if campus != nil || isDemo { ExamsTool(campus: campus) }
                case .laundry:
                    if isDemo { demoLaundry } else { LaundryTool(session: laundry) }
                #if os(iOS)
                case .scanLaundry(let request):
                    if isDemo {
                        demoLaundry.id(request)
                    } else {
                        LaundryTool(session: laundry, opensScannerOnAppearance: true).id(request)
                    }
                #endif
                }
            }
        }
        .environment(\.toolReauthenticate, onReauthenticate)
        .environment(\.libraryCampus, campus)
        .environment(\.campusCache, campus?.cache)
    }

    private var demoLaundry: some View {
        ReviewLaundryView()
    }

    /// 手机两列，iPad 三列；字号调到辅助功能大小时改成一列
    private var columns: [GridItem] {
        #if os(macOS)
        return [GridItem(.adaptive(minimum: 170), spacing: 12)]
        #else
        let count = dynamicTypeSize.isAccessibilitySize ? 1 : (horizontalSizeClass == .regular ? 3 : 2)
        return Array(repeating: GridItem(.flexible(), spacing: 10), count: count)
        #endif
    }

    private func toolSection<Tiles: View>(
        _ title: LocalizedStringKey, @ViewBuilder tiles: () -> Tiles
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)

            LazyVGrid(columns: columns, spacing: 10) {
                tiles()
            }
        }
    }

    private func tool<Destination: View>(
        _ title: LocalizedStringKey, icon: String, group: ToolGroup,
        @ViewBuilder destination: () -> Destination
    ) -> some View {
        NavigationLink(destination: destination) {
            ToolTile(title: title, icon: icon, group: group)
        }
        .buttonStyle(ToolTilePressStyle())
    }

    /// 没有学校会话时，教务和校园服务的位置换成登录提示
    private var signInCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .font(.title3.weight(.semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(ToolGroup.academic.symbol(colorScheme))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text("教务和校园服务需要学校账号")
                        .font(.subheadline.weight(.semibold))
                    Text("登录后可以查成绩、考试安排和图书馆。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Button("登录学校账号", action: onReauthenticate)
                .buttonStyle(.borderedProminent)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.fiveEggsSecondarySystemGroupedBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

// MARK: - 工具格子

/// 每组工具一个色相，用课表卡片那套“浅底深字”：一眼能看出哪些是教务、哪些是生活
private enum ToolGroup {
    case academic, services, life

    private var hue: Double {
        switch self {
        case .academic: 0.45
        case .services: 0.58
        case .life: 0.04
        }
    }

    func fill(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(hue: hue, saturation: 0.40, brightness: 0.30)
            : Color(hue: hue, saturation: 0.16, brightness: 0.97)
    }

    func symbol(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(hue: hue, saturation: 0.18, brightness: 0.97)
            : Color(hue: hue, saturation: 0.80, brightness: 0.40)
    }
}

private struct ToolTile: View {
    let title: LocalizedStringKey
    let icon: String
    let group: ToolGroup

    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 38
    #if os(macOS)
    @State private var hovering = false
    #endif

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(group.symbol(colorScheme))
                .frame(width: iconSize, height: iconSize)
                .background(
                    group.fill(colorScheme),
                    in: RoundedRectangle(cornerRadius: iconSize * 0.3, style: .continuous)
                )
                .accessibilityHidden(true)

            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.primary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .background(Color.fiveEggsSecondarySystemGroupedBackground, in: shape)
        .overlay { shape.strokeBorder(Color.primary.opacity(0.06)) }
        #if os(macOS)
        .overlay { shape.fill(group.symbol(colorScheme).opacity(hovering ? 0.07 : 0)) }
        .onHover { hovering = $0 }
        #endif
        .contentShape(shape)
    }
}

private struct ToolTilePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

// MARK: - 各工具页共用

private struct ToolReauthenticateKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
    @Entry var campusCache: CampusCache? = nil
    @Entry var libraryCampus: CampusSession? = nil
    @Entry var shuttlePortalPresentation: Binding<Bool>? = nil

    var toolReauthenticate: @MainActor @Sendable () -> Void {
        get { self[ToolReauthenticateKey.self] }
        set { self[ToolReauthenticateKey.self] = newValue }
    }
}

struct ToolQuery<Query: Hashable, Value: Sendable, Content: View>: View {
    let query: Query
    let load: (Query) async throws -> Value
    var restore: ((Query) async -> Value?)? = nil
    /// Receives the cache state captured before the request; the write is refused if a clear
    /// happened in between.
    var store: ((Query, Value, CampusCache.State?) async -> Void)? = nil
    var cacheState: (() async -> CampusCache.State?)? = nil
    var refreshID = 0
    @ViewBuilder let content: (Value) -> Content
    var versionedContent: ((Value, Int) -> Content)? = nil
    var loadingContent: ((Value?, Bool) -> Content)? = nil

    @Environment(\.toolReauthenticate) private var reauthenticate
    @State private var result: (Query, Value)?
    @State private var resultRevision = 0
    @State private var issue: (Query, Error)?
    @State private var requestID: UUID?
    @State private var retry = 0
    @State private var handledRetry = 0

    private var isShowingCachedResult: Bool { result?.0 == query }

    private var currentIssue: Error? {
        guard let issue, issue.0 == query else { return nil }
        return issue.1
    }

    private func issueSection(_ error: Error) -> some View {
        Section {
            ToolIssueView(
                error: error,
                compact: isShowingCachedResult,
                reauthenticate: { reauthenticate() },
                retry: { requestRetry() }
            )
        }
    }

    var body: some View {
        Group {
            // A cached overview can push an error row below the visible part of the list.
            if let error = currentIssue as? LibraryError {
                issueSection(error)
            }
            if let loadingContent {
                let value = result.flatMap { $0.0 == query ? $0.1 : nil }
                let isLoading = requestID != nil || (value == nil && issue?.0 != query)
                loadingContent(value, isLoading)
            } else if let result, result.0 == query {
                if let versionedContent { versionedContent(result.1, resultRevision) }
                else { content(result.1) }
            }
            if let error = currentIssue {
                if !(error is LibraryError) { issueSection(error) }
            } else if loadingContent == nil, !isShowingCachedResult {
                ProgressView("正在获取")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .listRowBackground(Color.clear)
            }
        }
        .task(id: Trigger(query: query, retry: retry)) {
            let isManual = handledRetry != retry
            // Group can attach this task again when the error section replaces the spinner.
            // Keep the failure visible until a new query or an explicit retry.
            guard isManual || issue?.0 != query else { return }
            handledRetry = retry
            await update(isManual: isManual)
        }
        .onChange(of: refreshID) { retry += 1 }
        .refreshable { await update(isManual: true) }
    }

    private func requestRetry() {
        issue = nil
        retry += 1
    }

    private struct Trigger: Hashable {
        let query: Query
        let retry: Int
    }

    private func update(isManual: Bool) async {
        guard !Task.isCancelled else { return }
        let id = UUID()
        requestID = id
        defer { if requestID == id { requestID = nil } }
        issue = nil
        if result?.0 != query {
            let cache = await restore?(query)
            guard requestID == id, !Task.isCancelled else { return }
            if let cache {
                result = (query, cache)
                resultRevision += 1
            }
        }
        // Captured before the request: a clear during the request makes the token stale and the
        // write is refused inside the cache actor.
        let token = await cacheState?()
        do {
            let value = try await CampusSession.$isManualRefresh.withValue(isManual) {
                try await load(query)
            }
            guard requestID == id, !Task.isCancelled else { return }
            result = (query, value)
            resultRevision += 1
            await store?(query, value, token)
        } catch {
            guard requestID == id, !Task.isCancelled else { return }
            #if DEBUG
            if !(error is SecondaryVerificationRequired) {
                if case LibraryError.ssoFailed(let reason) = error {
                    ShuttleDiagnostics.record("library SSO failed: \(reason)")
                }
                let errorType = String(reflecting: type(of: error))
                let code = (error as NSError).code
                Logger(subsystem: "top.listfx.FiveEggs", category: "ToolQuery")
                    .notice("Tool request failed (type: \(errorType, privacy: .public), code: \(code, privacy: .public))")
            }
            #endif
            issue = (query, error)
        }
    }
}

/// 获取失败时的提示。还没有数据时占满整块并居中；已经显示着上次的数据时，只在下面放一行
private struct ToolIssueView: View {
    let error: Error
    let compact: Bool
    let reauthenticate: @MainActor @Sendable () -> Void
    let retry: () -> Void
    @Environment(\.shuttlePortalPresentation) private var shuttlePortalPresentation
    @Environment(\.libraryCampus) private var libraryCampus
    @State private var showsLibraryLogin = false
    @State private var libraryVerified = false

    @ViewBuilder private var shuttlePortalButton: some View {
        if let shuttlePortalPresentation {
            Button("在 App 内打开门户") { shuttlePortalPresentation.wrappedValue = true }
        }
    }

    var body: some View {
        switch error {
        case let verification as SecondaryVerificationRequired:
            issue("需要完成学校验证", icon: "person.badge.key",
                  detail: LocalizedStringKey(verification.automaticRecoveryFailure?.localizedDescription ?? (verification.isAutomaticOTPFailure
                    ? "安全令牌自动验证未通过，请选择验证方式后继续。"
                    : "学校要求二次验证，完成后会继续获取数据。"))) {
                Button("继续验证", action: retry)
            }
        case WUSTLoginClientError.notAuthenticated:
            issue("学校登录已过期", icon: "person.crop.circle.badge.exclamationmark",
                  detail: "重新登录后就能继续查看。") {
                Button("重新登录", action: reauthenticate)
            }
        case WUSTLoginClientError.teachingSessionUnavailable:
            issue("教务系统暂不可用", icon: "calendar.badge.exclamationmark",
                  detail: "学校登录仍然有效，教务恢复后再试。") {
                Button("重试", action: retry)
            }
        case LaundryAuthError.loginRequired:
            issue("物联网设备账户登录已过期", icon: "washer", detail: "返回后重新登录物联网设备账户。") {
                EmptyView()
            }
        case CampusShuttleError.authenticationRequired, CampusShuttleError.unexpectedStatusCode(401):
            issue("校车门户需要登录", icon: "bus", detail: "打开校车门户完成学校认证，班次表会自动显示在 App 内。") {
                shuttlePortalButton
                Link("打开门户原表", destination: CampusShuttle.scheduleURL)
                Button("重试", action: retry)
            }
        case CampusShuttleError.invalidSchedule:
            issue("无法识别校车时刻表", icon: "bus", detail: "学校门户返回的表格无法读取。") {
                shuttlePortalButton
                Link("打开门户原表", destination: CampusShuttle.scheduleURL)
                Button("重试", action: retry)
            }
        case is CampusShuttleError:
            issue("学校门户查询失败", icon: "bus", detail: "暂时无法从学校门户获取校车时刻。") {
                shuttlePortalButton
                Link("打开门户原表", destination: CampusShuttle.scheduleURL)
                Button("重试", action: retry)
            }
        case AuthServerCredentialError.accountFrozen:
            issue("学校账号已冻结或锁定", icon: "lock.fill", detail: "已暂停自动登录。请按学校统一认证页面的提示处理，解冻后再重新登录。") {
                Button("返回登录页", action: reauthenticate)
            }
        case let failure as SecondClassError:
            let detail: LocalizedStringKey = switch failure {
            case .loginForm, .authenticationRequired: "学工系统未确认登录，暂时无法读取第二课堂成绩。"
            case .verificationRequired: "学工系统要求额外验证，请在学校页面完成。"
            case .casServiceNotRegistered: "统一认证未识别第二课堂登录地址。"
            case .unexpectedRedirect: "学工系统返回了非预期的跳转地址。"
            case .invalidResponse: "暂时无法识别学工系统返回的成绩数据。"
            case .unexpectedStatusCode(let status): "学工系统请求失败（HTTP \(status)）。"
            case .rejected: "学工系统拒绝了本次成绩查询。"
            }
            issue("第二课堂查询失败", icon: "star.bubble", detail: detail) {
                Button("重试", action: retry)
                Link("打开第二课堂", destination: URL(string: "https://xg.wust.edu.cn/xsfw/sys/dektapp/*default/index.do#/cjdcx")!)
            }
        case LibraryError.casServiceNotRegistered:
            issue("图书馆登录服务不可用", icon: "books.vertical", detail: "学校统一认证未识别图书馆登录地址。") {
                Button("重试", action: retry)
            }
        case LibraryError.authenticationRequired:
            librarySignIn("请在学校页面完成图书馆认证，无需退出五颗蛋。")
        case LibraryError.ssoFailed(let reason):
            switch reason {
            case .loginForm, .secondaryVerification, .gatewayVerification, .missingLibrarySession,
                 .statisticsRejected, .queryRejected, .httpStatus(401):
                librarySignIn(reason.libraryMessage)
            case .unrecognizedPage, .httpStatus:
                issue("图书馆验证未完成", icon: "books.vertical", detail: reason.libraryMessage) {
                    Button("重试", action: retry)
                }
            }
        case LibraryError.unexpectedRedirect:
            issue("图书馆验证未完成", icon: "books.vertical", detail: "图书馆登录跳转未完成，请关闭后重试。") {
                Button("重试", action: retry)
            }
        case is LibraryError:
            issue("图书馆查询失败", icon: "books.vertical", detail: "暂时无法获取图书馆数据。") {
                Button("重试", action: retry)
            }
        case let networkError as URLError:
            networkIssue(networkError.code)
        default:
            otherIssue
        }
    }

    private func librarySignIn(_ detail: LocalizedStringKey) -> some View {
        issue("需要登录图书馆", icon: "books.vertical", detail: detail) {
            if libraryCampus != nil {
                Button("登录图书馆") { showsLibraryLogin = true }
            }
            Button("重试", action: retry)
        }
        .onAppear {
            guard case LibraryError.ssoFailed(.loginForm) = error,
                  libraryCampus?.offerLibraryLoginOnce() == true else { return }
            showsLibraryLogin = true
        }
        .sheet(isPresented: $showsLibraryLogin, onDismiss: {
            guard libraryVerified else { return }
            libraryVerified = false
            retry()
        }) {
            if let libraryCampus {
                LibraryLoginSheet(campus: libraryCampus) {
                    libraryVerified = true
                    showsLibraryLogin = false
                }
            }
        }
    }

    private var otherIssue: some View {
        issue("没能获取数据", icon: "wifi.exclamationmark", detail: "暂时无法完成请求。") {
            Button("重试", action: retry)
        }
    }

    @ViewBuilder
    private func networkIssue(_ code: URLError.Code) -> some View {
        switch code {
        case .timedOut:
            issue("请求超时", icon: "clock.badge.exclamationmark", detail: "服务未能及时响应。") {
                Button("重试", action: retry)
            }
        case .notConnectedToInternet, .networkConnectionLost:
            issue("网络连接中断", icon: "wifi.exclamationmark", detail: "连接恢复后可以重试。") {
                Button("重试", action: retry)
            }
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateHasBadDate, .serverCertificateNotYetValid, .appTransportSecurityRequiresSecureConnection:
            issue("无法建立安全连接", icon: "lock.trianglebadge.exclamationmark", detail: "系统无法验证服务连接。") {
                Button("重试", action: retry)
            }
        default:
            otherIssue
        }
    }

    @ViewBuilder
    private func issue<Actions: View>(
        _ title: LocalizedStringKey, icon: String, detail: LocalizedStringKey,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        let buttons = actions()

        if compact, error is LibraryError {
            VStack(alignment: .leading, spacing: 8) {
                Label("正在显示上次保存的图书馆数据", systemImage: "clock.arrow.circlepath")
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) { buttons }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(.vertical, 4)
        } else if compact {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                buttons
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        } else {
            ContentUnavailableView {
                Label(title, systemImage: icon)
            } description: {
                Text(detail)
            } actions: {
                buttons
                    .buttonStyle(.bordered)
            }
            .listRowBackground(Color.clear)
        }
    }
}

struct CachedToolQuery<Query: Hashable & Encodable & Sendable, Value: Codable & Sendable, Content: View>: View {
    let key: String
    let query: Query
    let load: (Query) async throws -> Value
    var refreshID = 0
    @ViewBuilder let content: (Value) -> Content
    var versionedContent: ((Value, Int) -> Content)? = nil
    @Environment(\.campusCache) private var cache

    var body: some View {
        ToolQuery(
            query: query, load: load,
            restore: { query in await cache?.read(Value.self, key: key, query: query) },
            store: { query, value, token in await cache?.write(value, key: key, query: query, expected: token) },
            cacheState: { await cache?.state() },
            refreshID: refreshID,
            content: content,
            versionedContent: versionedContent
        )
    }
}

struct ToolRow: View {
    let title: String
    var detail: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.body.weight(.medium))
            if !detail.isEmpty {
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct ToolRows<Item, Row: View>: View {
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        if items.isEmpty {
            Text("暂无记录").foregroundStyle(.secondary)
        } else {
            ForEach(items.indices, id: \.self) { index in row(items[index]) }
        }
    }
}

struct ToolPageLinks: View {
    let previous: (() -> Void)?
    let next: (() -> Void)?

    var body: some View {
        if previous != nil || next != nil {
            HStack {
                if let previous { Button("上一页", action: previous) }
                Spacer()
                if let next { Button("下一页", action: next) }
            }
            .buttonStyle(.borderless)
        }
    }
}

enum ReviewSamples {
    private static let term = "2026-2027-1"
    private static let termName = "2026–2027 第一学期"

    static let gradeOptions = GradeQueryOptions(
        terms: [.init(id: term, name: termName)],
        courseNatures: [.init(id: "required", name: "必修")],
        displayModes: []
    )

    static func grades(_ query: GradeQuery) -> GradeReport {
        let columns = ["开课学期", "课程名称", "成绩", "学分", "课程性质"]
        let courses = [("高等数学", "92", "5"), ("程序设计基础", "86", "3")]
        let records = courses.filter {
            query.courseName.isEmpty || $0.0.localizedCaseInsensitiveContains(query.courseName)
        }.map { name, score, credits in
            GradeRecord(fields: zip(columns, [term, name, score, credits, "必修"]).map {
                GradeField(name: $0.0, value: $0.1)
            })
        }
        return GradeReport(query: query, columns: columns, records: records)
    }

    static let examOptions = ExamQueryOptions(
        terms: [.init(id: term, name: termName)],
        categories: [],
        selectedTermID: term,
        selectedCategoryID: nil
    )

    static func exams(_ query: ExamQuery) -> ExamSchedule {
        let fields = [
            ExamField(name: "课程名称", value: "高等数学"),
            ExamField(name: "时间", value: "2027-01-08 09:00–11:00"),
            ExamField(name: "校区", value: "黄家湖"),
            ExamField(name: "场地", value: "教三楼 302"),
            ExamField(name: "座位号", value: "16")
        ]
        return ExamSchedule(query: query, lists: [
            .init(source: .centralized, columns: fields.map(\.name),
                  arrangements: [.init(source: .centralized, fields: fields, timeRange: nil)])
        ])
    }

    static func credits() throws -> CreditProgress {
        try decode("""
        {
          "courseCategories":[{"name":"专业必修","requiredCredits":80,"earnedCredits":12}],
          "generalElectives":[{"name":"通识选修","requiredCredits":10,"earnedCredits":2}],
          "courses":[{"termID":"2026-2027-1","courseID":"DEMO-01","courseName":"程序设计基础",
                      "credits":3,"courseNature":"必修","status":"已获得学分"}]
        }
        """)
    }

    static func secondClass() throws -> SecondClassTranscript {
        try decode("""
        {"earnedCredits":2,"evaluation":"良好","categories":[
          {"id":"demo","name":"志愿服务","requiredCredits":4,"earnedCredits":2,
           "requirements":[{"kind":"required","requiredCredits":4,"earnedCredits":2}]}
        ]}
        """)
    }

    static let trainingPlan = TrainingPlan(title: "计算机科学与技术 · 示例培养方案", blocks: [
        .paragraph(text: "培养目标"),
        .paragraph(text: "掌握计算机科学基础、程序设计和软件工程方法。"),
        .paragraph(text: "主要课程"),
        .paragraph(text: "程序设计基础、数据结构、计算机网络、操作系统。")
    ])

    static func shuttle() throws -> CampusShuttleSchedule {
        try decode("""
        {"title":"示例校车时刻","departures":[
          {"operatingDays":"工作日","origin":"黄家湖","destination":"青山",
           "departureTime":"08:00","route":"黄家湖 → 青山"}
        ],"notes":["示例班次"]}
        """)
    }

    static func libraryStatistics() throws -> LibraryStatistics {
        try decode("""
        {"fields":{"loanCount":1,"expireCount":1,"requestCount":1,"booklistCount":1,"fineSum":0}}
        """)
    }

    static func loans(_ pageNumber: Int) throws -> LibraryPage<LibraryLoan> {
        let loan: LibraryLoan = try decode("""
        {"bibId":"demo-01","title":"数据结构","author":"示例作者","location":"黄家湖图书馆",
         "loanDate":"2026-11-25","dueDate":"2026-12-12"}
        """)
        return page(pageNumber, items: [loan])
    }

    static func booklist() throws -> LibraryBooklist {
        try decode("""
        {"fields":{"_id":"demo","booklistName":"计算机基础","description":"演示书单","recordCount":1}}
        """)
    }

    static func page<Item>(_ number: Int, items: [Item]) -> LibraryPage<Item>
    where Item: Codable & Hashable & Sendable {
        LibraryPage(currentPage: number, pageSize: 20, totalPages: 1,
                    totalItems: items.count, items: number == 1 ? items : [])
    }

    private static func decode<Value: Decodable>(_ json: String) throws -> Value {
        try JSONDecoder().decode(Value.self, from: Data(json.utf8))
    }
}

private struct ReviewLaundryView: View {
    @Environment(ReviewDemoState.self) private var review
    private let rooms = ["学生公寓洗衣房", "南区洗衣房"]

    var body: some View {
        @Bindable var review = review
        List {
            Section("洗衣房") {
                Picker("选择洗衣房", selection: $review.room) {
                    ForEach(rooms, id: \.self) { Text($0) }
                }
                let first = review.room == rooms[0]
                machine(first ? "洗衣机 08" : "洗衣机 12", room: review.room)
                LabeledContent(first ? "洗衣机 09" : "洗衣机 13", value: first ? "使用中 · 剩余 18 分钟" : "维护中")
            }
            Section("用水设备") {
                NavigationLink("直饮水机 03") { LaundryScanView(example: .exampleDrinkingWater) }
                NavigationLink("热水淋浴 06") { LaundryScanView(example: .exampleShower) }
            }
            Section {
                NavigationLink("管理关注") {
                    List {
                        if review.follows.isEmpty { Text("暂无关注，可在洗衣房点击星标添加。") }
                        ForEach(review.follows.sorted(), id: \.self) { name in
                            machine(name, room: name == "洗衣机 08" ? rooms[0] : rooms[1])
                        }
                    }.navigationTitle("管理关注")
                }
                NavigationLink("历史订单") {
                    List(review.orders) { order in
                        NavigationLink {
                            List {
                                LabeledContent("示例设备", value: order.device)
                                LabeledContent("模式", value: order.mode)
                                LabeledContent("结算时间", value: order.date.formatted())
                                LabeledContent("示例金额", value: "¥" + order.price)
                                Text("模拟结算完成，未实际扣款。")
                            }.navigationTitle("订单详情")
                        } label: {
                            LabeledContent(order.device, value: "¥" + order.price)
                        }
                    }.navigationTitle("历史订单")
                }
            } footer: { Text("设备状态和订单均为演示数据，退出演示后清除。") }
        }.navigationTitle("饮水洗衣")
    }

    private func machine(_ name: String, room: String) -> some View {
        HStack {
            Button {
                if !review.follows.insert(name).inserted { review.follows.remove(name) }
            } label: {
                Image(systemName: review.follows.contains(name) ? "star.fill" : "star")
                    .frame(width: 36, height: 40)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(review.follows.contains(name) ? "取消关注" : "关注设备")
            NavigationLink {
                LaundryScanView(example: .reviewWasher(name, room: room))
            } label: {
                VStack(alignment: .leading) {
                    Text(name)
                    Text(room + " · 空闲").font(.caption).foregroundStyle(.secondary)
                }.accessibilityElement(children: .ignore).accessibilityLabel(Text(name))
            }
        }
    }
}
