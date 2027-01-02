import SwiftUI
import WUSTFoundation

struct CampusToolsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    enum Destination: Hashable {
        case tool(CampusTool)
        #if os(iOS)
        case scanLaundry(UUID)
        #endif
    }

    @Binding var theme: AppTheme
    let campus: CampusSession?
    let onReauthenticate: @MainActor @Sendable () -> Void
    let laundry: LaundrySession
    var isDemo = false
    @Binding var destination: Destination?
    @State private var selection = ToolSelection()
    @Namespace private var toolTransition
    @Environment(ReviewDemoState.self) private var review: ReviewDemoState?

    private var availableTools: [CampusTool] {
        CampusTool.available(signedIn: campus != nil, demo: isDemo).filter { tool in
            if tool == .evaluation { return isDemo || campus?.hasOpenEvaluation == true }
            guard tool.usesMiniCard else { return true }
            if isDemo { return review?.disconnectedPlatforms.contains(tool) == false }
            return campus?.isLearningSignedIn(tool) == true
        }
    }

    #if os(iOS)
    private var usesPhoneInsets: Bool { UIDevice.current.userInterfaceIdiom != .pad }
    #endif

    var body: some View {
        #if os(iOS)
        if usesPhoneInsets {
            GeometryReader { container in
                toolsStack(topInset: container.safeAreaInsets.top)
            }
        } else {
            toolsStack(topInset: 0)
        }
        #else
        toolsStack(topInset: 0)
        #endif
    }

    private func toolsStack(topInset: CGFloat) -> some View {
        NavigationStack {
            CampusToolsHome(
                toolTransition: toolTransition,
                tools: availableTools,
                campus: isDemo ? nil : campus,
                showsSignIn: campus == nil && !isDemo,
                onSignIn: onReauthenticate,
                onSelect: { tool in
                    guard destination == nil else { return }
                    selection.select(tool)
                }
            )
            #if os(iOS)
            .background(ToolAppearanceObserver(backTitle: String(localized: "工具"), willReturn: {
                selection.beginReturn()
            }, changed: { visible in
                if visible { selection.finishReturn() }
                else { selection.cancelReturn() }
            }))
            // iPad shares the top bar with the tabs. Keep its system inset even
            // when the navigation title is empty. Phones only need the outer inset.
            .padding(.top, topInset)
            .ignoresSafeArea(.container, edges: usesPhoneInsets ? .top : [])
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbarBackground(.hidden, for: .navigationBar)
            #elseif !os(macOS)
            .toolbar(.hidden, for: .navigationBar)
            #endif
            .navigationDestination(item: $selection.selected) { tool in
                #if os(iOS)
                let destination = page(for: tool).modifier(ToolTransitionInteraction())
                if reduceMotion {
                    destination
                } else {
                    destination.navigationTransition(.zoom(sourceID: tool, in: toolTransition))
                }
                #else
                page(for: tool)
                #endif
            }
            .navigationDestination(item: $destination) { destination in
                switch destination {
                case .tool(let tool):
                    if availableTools.contains(tool) {
                        page(for: tool)
                    } else if tool.usesMiniCard, campus != nil || isDemo {
                        // The platform may still be restoring. Never open its task cache before sign-in.
                        ContentUnavailableView {
                            Label(String(localized: tool.title), systemImage: "person.crop.circle")
                        } description: {
                            Text("如果尚未登录，请前往设置中的「学习平台」。")
                        } actions: {
                            NavigationLink("学习平台设置") {
                                SettingView(theme: $theme,
                                            studentID: campus?.cache.studentID, learningCampus: campus)
                                    .fiveEggsInlineTitle()
                            }
                        }
                    }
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
        #if os(iOS)
        .onChange(of: destination) { _, _ in selection.cancelReturn() }
        .task(id: selection.next) {
            guard !Task.isCancelled, destination == nil else { return }
            selection.openNext(available: availableTools)
        }
        #endif
        .onChange(of: availableTools) { _, tools in
            if destination == .tool(.evaluation), !tools.contains(.evaluation) { destination = nil }
            if let selected = selection.selected, !tools.contains(selected) {
                selection.selected = nil
            }
        }
        .environment(\.toolReauthenticate, onReauthenticate)
        .environment(isDemo ? nil : campus?.campusCard)
        .environment(\.libraryCampus, campus)
        .environment(\.campusCache, campus?.cache)
        .environment(\.toolReconnectID, campus?.toolReconnectID ?? 0)
    }

    private func page(for tool: CampusTool) -> some View {
        toolContent(for: tool)
            .environment(\.toolReauthenticate, {
                if let campus, !isDemo {
                    FiveEggsRuntime.shared.requestReauthentication(owner: campus, tool: tool)
                } else { onReauthenticate() }
            })
            .onAppear { AppDebug.log("tool.open \(tool.rawValue)") }
            .onDisappear { AppDebug.log("tool.close \(tool.rawValue)") }
    }

    @ViewBuilder
    private func toolContent(for tool: CampusTool) -> some View {
        switch tool {
        case .chaoxing:
            if isDemo { ReviewLearningTool(tool: tool) }
            else if let campus { ChaoxingCourseTasksTool(campus: campus).id(ObjectIdentifier(campus)) }
        case .zhihuishu:
            if isDemo { ReviewLearningTool(tool: tool) }
            else if let campus { ZhihuishuTool(campus: campus).id(ObjectIdentifier(campus)) }
        case .pta:
            if isDemo { ReviewLearningTool(tool: tool) }
            else if let campus { PTATool(session: campus.pta).id(ObjectIdentifier(campus)) }
        case .educg:
            if isDemo { ReviewLearningTool(tool: tool) }
            else if let campus { EducgTool(session: campus.educg).id(ObjectIdentifier(campus)) }
        case .weLearn:
            if isDemo { ReviewLearningTool(tool: tool) }
            else if let campus { WeLearnTool(session: campus.weLearn).id(ObjectIdentifier(campus)) }
        case .grades: GradesTool(campus: campus)
        case .exams: ExamsTool(campus: campus)
        case .credits: CreditsTool(campus: campus)
        case .training: TrainingPlanTool(campus: campus)
        case .secondClass: SecondClassTool(campus: campus)
        case .evaluation:
            if isDemo {
                if let review { EvaluationTool(source: .demo(review.evaluations)) }
            } else if let campus {
                EvaluationTool(source: .school(campus)).id(ObjectIdentifier(campus))
            }
        case .library: LibraryTool(campus: campus)
        case .shuttle: ShuttleTool(campus: campus)
        case .notices:
            if isDemo {
                NoticesTool(reader: .demo)
            } else if let campus {
                NoticesTool(reader: .school(campus)).id(ObjectIdentifier(campus))
            }
        case .campusCard:
            if isDemo { ReviewCampusCard().navigationTitle("一卡通").fiveEggsInlineTitle() }
            else if let campus { CampusCardTool(session: campus.campusCard).id(ObjectIdentifier(campus)) }
        case .laundry:
            if isDemo { demoLaundry } else { LaundryTool(session: laundry) }
        }
    }

    private var demoLaundry: some View {
        ReviewLaundryView()
    }
}

/// The grid can reappear before SwiftUI clears the old destination, or vice versa.
struct ToolSelection {
    var selected: CampusTool?
    private var origin: CampusTool?
    private enum Phase { case idle, returning, gridVisible }
    private var phase = Phase.idle
    private var pending: CampusTool?

    var next: CampusTool? { phase == .gridVisible && selected == nil ? pending : nil }

    mutating func select(_ tool: CampusTool) {
        if phase == .returning || (phase == .gridVisible && (selected != nil || pending != nil)) {
            if tool != origin { pending = tool }
        } else if selected == nil {
            phase = .idle
            origin = tool
            selected = tool
        }
    }

    mutating func beginReturn() { phase = .returning }
    mutating func finishReturn() { phase = .gridVisible }

    mutating func cancelReturn() {
        phase = .idle
        pending = nil
    }

    mutating func openNext(available: [CampusTool]) {
        guard let tool = next else { return }
        pending = nil
        if available.contains(tool) { select(tool) }
    }
}

#if os(iOS)
/// Only the settled page should accept a tap. In particular, a List row must
/// not queue a push while its parent is zooming back into the tools grid.
private struct ToolTransitionInteraction: ViewModifier {
    @State private var ready = false

    func body(content: Content) -> some View {
        content
            .allowsHitTesting(ready)
            .background(ToolAppearanceObserver { ready = $0 })
    }
}

private struct ToolAppearanceObserver: UIViewControllerRepresentable {
    var backTitle: String? = nil
    var willReturn: (() -> Void)? = nil
    let changed: (Bool) -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.view.isUserInteractionEnabled = false
        controller.backTitle = backTitle
        controller.willReturn = willReturn
        controller.changed = changed
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.backTitle = backTitle
        controller.willReturn = willReturn
        controller.changed = changed
    }

    final class Controller: UIViewController {
        var backTitle: String?
        var willReturn: (() -> Void)?
        var changed: ((Bool) -> Void)?

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            if transitionCoordinator?.initiallyInteractive == true { willReturn?() }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            // Configure history after the pop settles. Keep the visible back
            // button compact so its label cannot fade separately during zoom.
            if let backTitle, let navigationController {
                var owner: UIViewController = self
                while let parent = owner.parent, parent !== navigationController {
                    owner = parent
                }
                let item = owner.navigationItem
                if item.backButtonDisplayMode != .minimal {
                    item.backButtonDisplayMode = .minimal
                }
                if item.backButtonTitle != backTitle {
                    item.backButtonTitle = backTitle
                }
            }
            changed?(true)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            changed?(false)
        }
    }
}
#endif

// MARK: - 各工具页共用

private struct ToolReauthenticateKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
    @Entry var toolReconnectID = 0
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
    var restore: ((Query) async -> (value: Value, fresh: Bool, updatedAt: Date?)?)? = nil
    /// Receives the cache state captured before the request; the write is refused if a clear
    /// happened in between.
    var store: ((Query, Value, CampusCache.State?) async -> Void)? = nil
    var cacheState: (() async -> CampusCache.State?)? = nil
    var refreshID = 0
    var compactErrors = false
    @ViewBuilder let content: (Value) -> Content
    var versionedContent: ((Value, Int) -> Content)? = nil
    var loadingContent: ((Value?, Bool) -> Content)? = nil

    @Environment(\.toolReauthenticate) private var reauthenticate
    @State private var result: (Query, Value)?
    @State private var resultRevision = 0
    @State private var lastSuccess: Date?
    @State private var issue: (Query, Error)?
    @State private var requestID: UUID?
    @State private var retry = 0
    @State private var handledRetry = 0
    @State private var activeTrigger: (trigger: Trigger, manual: Bool)?
    @Environment(\.toolReconnectID) private var reconnectID
    @State private var reconnectAttempt: Trigger?
    var responseLimit: Duration = .seconds(90)

    private var isShowingCachedResult: Bool { result?.0 == query }

    private var currentIssue: Error? {
        guard let issue, issue.0 == query else { return nil }
        return issue.1
    }

    private var isCreditReport: Bool { Value.self == CreditProgress.self }

    @ViewBuilder
    private func issueSection(_ error: Error) -> some View {
        if isShowingCachedResult, let lastSuccess, !campusReadCancelled(error) {
            Label {
                Text("上次更新 \(lastSuccess.formatted(date: .abbreviated, time: .shortened))")
            } icon: { Image(systemName: "clock") }
            .font(.footnote).foregroundStyle(.secondary)
            .accessibilityIdentifier("tool.lastSuccess")
        }
        if campusReadCancelled(error) {
            if !isShowingCachedResult { Button("重新获取", action: requestRetry) }
        } else if isCreditReport, let problem = CreditRefreshIssue(error) {
            VStack(alignment: .leading, spacing: 6) {
                Label(isShowingCachedResult ? "学分刷新失败，显示上次结果" : "未能获取学分进度",
                      systemImage: "exclamationmark.triangle")
                    .font(.subheadline.weight(.semibold))
                Text(problem.message).font(.footnote).foregroundStyle(.secondary)
                if let failure = error as? WUSTFailure {
                    CampusReportView(report: CampusReadReport(failure))
                }
                if requestID != nil {
                    ProgressView("正在刷新")
                } else {
                    Button("重试", action: requestRetry).buttonStyle(.bordered).controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Section {
                ToolIssueView(
                    error: error,
                    compact: compactErrors || isShowingCachedResult,
                    reauthenticate: { reauthenticate() },
                    retry: { requestRetry() }
                )
            }
        }
    }

    private var showIssueFirst: Bool {
        isCreditReport || currentIssue is LibraryError || (currentIssue as? WUSTFailure)?.service == .library
    }

    private var sections: some View {
        Group {
            // A cached overview can push an error row below the visible part of the list.
            if let error = currentIssue, showIssueFirst {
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
                if !showIssueFirst { issueSection(error) }
            } else if loadingContent == nil, !isShowingCachedResult {
                ProgressView("正在获取")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .listRowBackground(Color.clear)
            }
        }
    }

    var body: some View {
        Group {
            // Keep a single task host when the credit warning appears alongside a cached board.
            if isCreditReport {
                VStack(alignment: .leading, spacing: 12) { sections }
            } else {
                sections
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
        .onChange(of: reconnectID) {
            // Only retry cache-backed read-only tools. A timeout, payment, device
            // command or authentication error must not be replayed on a path change.
            guard cacheState != nil, restore != nil, requestID == nil,
                  let error = currentIssue, Self.lostConnection(error) else { return }
            reconnectAttempt = Trigger(query: query, retry: retry)
        }
        .task(id: reconnectAttempt) {
            guard let attempt = reconnectAttempt else { return }
            defer { if reconnectAttempt == attempt { reconnectAttempt = nil } }
            guard attempt == Trigger(query: query, retry: retry), requestID == nil,
                  let error = currentIssue, Self.lostConnection(error) else { return }
            await CampusSession.$isReconnectRead.withValue(true) { await update(isManual: false) }
        }
        .onChange(of: query) { reconnectAttempt = nil }
        .onChange(of: refreshID) { retry += 1 }
        .refreshable { await update(isManual: true) }
    }

    private static func lostConnection(_ error: Error) -> Bool {
        let code: URLError.Code
        if let error = error as? URLError { code = error.code }
        else if let failure = error as? WUSTFailure, case .network(let reason) = failure.reason { code = reason }
        else { return false }
        return code == .notConnectedToInternet || code == .networkConnectionLost
    }

    private func requestRetry() {
        if !isCreditReport { issue = nil }
        retry += 1
    }

    private struct Trigger: Hashable {
        let query: Query
        let retry: Int
    }

    private func update(isManual: Bool) async {
        guard !Task.isCancelled else { return }
        let trigger = Trigger(query: query, retry: retry)
        // A manual refresh can supersede a passive read (e.g. to allow verification).
        // Two gestures for the same in-flight manual refresh must share its result.
        if let activeTrigger, activeTrigger.trigger == trigger, !isManual || activeTrigger.manual { return }
        activeTrigger = (trigger, isManual)
        let id = UUID()
        requestID = id
        // Bound the UI wait even when an underlying read ignores cancellation.
        // Do not retry, invalidate credentials, or interrupt a verification sheet.
        let deadline = Task { @MainActor in
            repeat {
                do { try await Task.sleep(for: responseLimit) } catch { return }
                guard requestID == id else { return }
            } while FiveEggsRuntime.shared.session?.campus.pendingVerification != nil
            requestID = nil
            activeTrigger = nil
            issue = (query, URLError(.timedOut))
        }
        defer { deadline.cancel() }
        var trace = AppDebug.Trace("query.\(Value.self) manual=\(isManual)", id: id)
        defer { trace?.finish() }
        defer {
            if requestID == id {
                requestID = nil
                activeTrigger = nil
            }
        }
        let priorIssue = currentIssue
        if !isCreditReport || issue?.0 != query { issue = nil }
        if let restore, result?.0 != query || !isManual {
            let snapshot = await restore(query)
            guard requestID == id, !Task.isCancelled else { return }
            if let snapshot {
                if result?.0 != query || snapshot.fresh && !isManual {
                    result = (query, snapshot.value)
                    lastSuccess = snapshot.updatedAt
                    resultRevision += 1
                }
                if snapshot.fresh && !isManual { issue = nil; return }
            }
        }
        // Captured before the request: a clear during the request makes the token stale and the
        // write is refused inside the cache actor.
        let token = await cacheState?()
        guard requestID == id, !Task.isCancelled else { return }
        do {
            let value = try await CampusSession.$isManualRefresh.withValue(isManual) {
                return try await LoginDiagnostics.$requestID.withValue(String(id.uuidString.prefix(8))) {
                    try await load(query)
                }
            }
            guard requestID == id, !Task.isCancelled else { return }
            if let token, (await cacheState?())?.generation != token.generation { throw CancellationError() }
            guard requestID == id, !Task.isCancelled else { return }
            issue = nil
            result = (query, value)
            lastSuccess = cacheState == nil ? nil : .now
            trace?.result("success")
            resultRevision += 1
            deadline.cancel()
            await store?(query, value, token)
        } catch {
            guard requestID == id, !Task.isCancelled else { return }
            if campusReadCancelled(error) {
                trace?.result("cancelled")
                if CampusSession.isReconnectRead, let priorIssue { issue = (query, priorIssue) }
                else { issue = isShowingCachedResult ? nil : (query, CancellationError()) }
                return
            }
            trace?.failure(error)
            if isCreditReport, let failure = error as? WUSTFailure {
                AppDebug.log("credits.failed id=\(failure.diagnosticID) code=\(failure.code.rawValue) stage=\(CreditRefreshIssue(error)?.rawValue ?? "other") cached=\(isShowingCachedResult)")
            }
            #if DEBUG
            if !(error is SecondaryVerificationRequired) {
                if case LibraryError.ssoFailed(let reason) = error {
                    ShuttleDiagnostics.record("library SSO failed: \(reason)")
                }
                let resultType = String(describing: Value.self)
                LoginDiagnostics.record("tool result=\(resultType) manual=\(isManual) \(LoginDiagnostics.failure(error))")
            }
            #endif
            issue = (query, error)
        }
    }
}

/// 获取失败时的提示。还没有数据时占满整块并居中；已经显示着上次的数据时，只在下面放一行
struct ToolIssueView: View {
    let error: Error
    let compact: Bool
    let reauthenticate: @MainActor @Sendable () -> Void
    let retry: () -> Void
    @Environment(ReviewDemoState.self) private var review: ReviewDemoState?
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
        if campusReadCancelled(error) {
            if !compact { Button("重新获取", action: retry) }
        } else {
            presentation
            if let failure = error as? WUSTFailure {
                CampusReportView(report: CampusReadReport(failure))
            }
        }
    }

    @ViewBuilder private var presentation: some View {
        switch error {
        case let verification as SecondaryVerificationRequired:
            issue("需要完成学校验证", icon: "person.badge.key",
                  detail: LocalizedStringKey(verification.automaticRecoveryFailure?.displayMessage ?? (verification.isAutomaticOTPFailure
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
        case let failure as SmartLaundryError:
            issue("U净查询失败", icon: "washer", detail: LocalizedStringKey(failure.localizedDescription)) {
                Button("重试", action: retry)
            }
        case LaundryAuthError.loginRequired:
            issue("物联网设备账户登录已过期", icon: "washer", detail: "返回后重新登录物联网设备账户。") {
                EmptyView()
            }
        case NoticeError.authenticationRequired:
            if review != nil {
                issue("该通知需要学校认证", icon: "person.badge.key", detail: "请打开原文，完成学校认证后查看。") {
                    Button("重试", action: retry)
                }
            } else {
                issue("通知认证未通过", icon: "person.badge.key", detail: "学校仍要求认证，请重新登录或打开原文查看。") {
                    Button("重新认证", action: reauthenticate)
                }
            }
        case let failure as NoticeError:
            let detail: LocalizedStringKey = switch failure {
            case .unexpectedStatusCode(let code): "通知请求失败（HTTP \(code)）。"
            case .invalidDocument: "学校返回的文件不是有效的 PDF。"
            case .documentTooLarge: "PDF 文件过大，请打开原文查看。"
            case .unsupportedURL, .invalidURL, .unexpectedRedirect: "通知地址或跳转异常，请打开原文查看。"
            default: "无法识别通知内容，请打开原文查看。"
            }
            issue("通知加载失败", icon: "doc.text.magnifyingglass", detail: detail) {
                Button("重试", action: retry)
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
        case let failure as ChaoxingInboxError:
            let detail: LocalizedStringKey = switch failure {
            case .loginForm: "超星登录未完成，请稍后重试。"
            case .authenticationRequired: "超星未确认登录状态，请稍后重试。"
            case .unexpectedStatusCode(let status): "超星请求失败（HTTP \(status)）。"
            case .response: "无法识别超星返回的数据。"
            case .rejected: "超星拒绝了本次查询。"
            }
            issue("超星刷新失败", icon: "list.clipboard", detail: detail) {
                Button("重试", action: retry)
                if failure == .loginForm {
                    Button("重新认证", action: reauthenticate)
                }
            }
        case let failure as WUSTFailure where failure.isRetryable && failure.code == .maintenance:
            issue("服务正在维护", icon: "wrench.and.screwdriver",
                  detail: "请稍后重试。") {
                Button("重试", action: retry)
            }
        case let failure as WUSTFailure where failure.isRetryable && failure.code == .timeout:
            networkIssue(.timedOut)
        case let failure as WUSTFailure where failure.isRetryable &&
            (failure.reason == .network(.notConnectedToInternet) || failure.reason == .network(.networkConnectionLost)):
            networkIssue(.notConnectedToInternet)
        case let failure as WUSTFailure:
            issue("没能获取数据", icon: "exclamationmark.triangle", detail: LocalizedStringKey(campusErrorMessage(failure))) {
                if failure.isRetryable { Button("重试", action: retry) }
                else if failure.recovery == .authenticateService && failure.service == .authentication {
                    Button("重新登录", action: reauthenticate)
                }
            }
        case let failure as SecondClassError:
            let detail: LocalizedStringKey = switch failure {
            case .loginForm, .authenticationRequired: "学工系统未确认登录，暂时无法读取第二课堂成绩。"
            case .verificationRequired: "学工系统要求额外验证，请在学校页面完成。"
            case .casServiceNotRegistered: "统一认证未识别第二课堂登录地址。"
            case .unexpectedRedirect: "学工系统返回了非预期的跳转地址。"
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
        case LibraryError.payloadFailure(let reason):
            issue("图书馆查询失败", icon: "books.vertical", detail: LocalizedStringKey(campusErrorMessage(reason))) {
                Button("重试", action: retry)
            }
        case GradeError.responseTooLarge, ExamError.responseTooLarge, PersonalCenterError.responseTooLarge,
             is StudentInfoParserError, is AuthServerPasskeyError, AuthServerLoginError.responseFailure,
             WUSTLoginClientError.staleVerification, WUSTLoginClientError.verificationMethodMismatch,
             is ChaoxingCourseError, LaundryQueryError.responseFailure:
            issue("没能获取数据", icon: "exclamationmark.triangle", detail: LocalizedStringKey(campusErrorMessage(error))) {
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
        case .badURL, .unsupportedURL, .httpTooManyRedirects:
            issue("无法访问服务地址", icon: "network.slash", detail: "连接服务或打开跳转页面时出错，请稍后重试。") {
                Button("重试", action: retry)
            }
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
    var loadingContent: ((Value?, Bool) -> Content)? = nil
    @Environment(\.campusCache) private var cache

    var body: some View {
        ToolQuery(
            query: query, load: load,
            restore: { query in await cache?.toolSnapshot(Value.self, key: key, query: query) },
            store: { query, value, token in await cache?.write(value, key: key, query: query, expected: token) },
            cacheState: { await cache?.state() },
            refreshID: refreshID,
            content: content,
            versionedContent: versionedContent,
            loadingContent: loadingContent
        )
    }
}

extension CachedToolQuery {
    /// 在缓存和网络返回前用同一个视图展示空读数，避免先移除卡片再插入。
    init(metricKey: String, query: Query, load: @escaping (Query) async throws -> Value,
         @ViewBuilder readings: @escaping (Value?) -> Content) {
        self.init(key: metricKey, query: query, load: load, content: { readings($0) },
                  loadingContent: { value, _ in readings(value) })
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
    private static let termName = String(localized: "2026–2027 第一学期")

    static let gradeOptions = GradeQueryOptions(
        terms: [.init(id: term, name: termName)],
        courseNatures: [.init(id: "required", name: String(localized: "必修"))],
        displayModes: []
    )

    static func grades(_ query: GradeQuery) -> GradeReport {
        let columns = ["开课学期", "课程名称", "成绩", "学分", "课程性质"]
        let courses = [(String(localized: "高等数学"), "92", "5"), (String(localized: "程序设计基础"), "86", "3")]
        let records = courses.filter {
            query.courseName.isEmpty || $0.0.localizedCaseInsensitiveContains(query.courseName)
        }.map { name, score, credits in
            GradeRecord(fields: zip(columns, [term, name, score, credits, String(localized: "必修")]).map {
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
            ExamField(name: "课程名称", value: String(localized: "高等数学")),
            ExamField(name: "时间", value: "2027-01-08 09:00–11:00"),
            ExamField(name: "校区", value: String(localized: "黄家湖")),
            ExamField(name: "场地", value: String(localized: "教三楼 302")),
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

    static let trainingPlan = TrainingPlan(title: String(localized: "计算机科学与技术 示例培养方案"), blocks: [
        .paragraph(text: String(localized: "培养目标")),
        .paragraph(text: String(localized: "掌握计算机科学基础、程序设计和软件工程方法。")),
        .paragraph(text: String(localized: "主要课程")),
        .paragraph(text: String(localized: "程序设计基础、数据结构、计算机网络、操作系统。"))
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
        // Localize sample values only. Field names and status codes drive parsing and filtering.
        func translated(_ value: Any) -> Any {
            switch value {
            case let text as String where text.unicodeScalars.contains(where: { $0.properties.isIdeographic }) && text != "已获得学分":
                return Bundle.main.localizedString(forKey: text, value: nil, table: nil)
            case let list as [Any]: return list.map(translated)
            case let object as [String: Any]: return object.mapValues(translated)
            default: return value
            }
        }
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8))
        let data = try JSONSerialization.data(withJSONObject: translated(object))
        return try JSONDecoder().decode(Value.self, from: data)
    }
}

private struct ReviewLaundryView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(ReviewDemoState.self) private var review
    private let rooms = ["学生公寓洗衣房", "南区洗衣房"]

    var body: some View {
        @Bindable var review = review
        List {
            Section("洗衣房") {
                if typeSize.isAccessibilitySize {
                    Menu {
                        Picker("选择洗衣房", selection: $review.room) {
                            ForEach(rooms, id: \.self) { Text($0) }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("选择洗衣房").font(.caption).foregroundStyle(.secondary)
                            Text(review.room).multilineTextAlignment(.leading)
                        }
                    }
                } else {
                    Picker("选择洗衣房", selection: $review.room) {
                        ForEach(rooms, id: \.self) { Text($0) }
                    }
                }
                let first = review.room == rooms[0]
                machine(first ? "洗衣机 08" : "洗衣机 12", room: review.room)
                LabeledContent(first ? "洗衣机 09" : "洗衣机 13", value: first ? "使用中 剩余 18 分钟" : "维护中")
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
                    Text(room + " 空闲").font(.caption).foregroundStyle(.secondary)
                }.accessibilityElement(children: .ignore).accessibilityLabel(Text(name))
            }
        }
    }
}
