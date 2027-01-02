//
//  FiveEggsApp.swift
//  FiveEggs
//
//  Created by 曹恩铭 on 2026/11/27.
//

import UserNotifications
import OSLog
import Network
import CloudKit
import CoreSpotlight
import Combine
import SwiftUI
import SwiftData
import WUSTFoundation
#if os(iOS)
import UIKit
#endif

@main
struct FiveEggsApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(FiveEggsAppDelegate.self) private var appDelegate
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("appTheme") private var theme: AppTheme = .system
    @AppStorage(AppPalette.storageKey) private var palette: AppPalette = .single
    @State private var accountRuntime = FiveEggsRuntime.shared
    @State private var widgetRoute: CampusWidgetKind?
    #if os(macOS)
    @AppStorage("showCampusMenuBar") private var showCampusMenuBar = false
    #endif
    @AppStorage(TimetableCampus.storageKey) private var timetableCampus: TimetableCampus = .huangjiahu

    init() {
        AppDebug.start()
        #if DEBUG || FIVE_EGGS_BENCHMARK
        if FiveEggsRuntime.isOfflineTest { return }
        #endif
        UNUserNotificationCenter.current().delegate = MeterNotificationDelegate.shared
        CloudSync.ensureDefaultEnabled()
        #if os(iOS)
        // Install the delegate on process launch, including a Watch Connectivity wake.
        _ = FiveEggsRuntime.shared.watch
        Task { await LaundryLiveActivities.stopReviewDemo() }
        #endif
    }

    private struct CloudTaskID: Equatable {
        let phase: ScenePhase
        let enabled: Bool
        let request: Int
        let didLoadAccount: Bool
        let sessionID: ObjectIdentifier?
    }

    var body: some Scene {
        mainWindow
        #if os(iOS)
            .backgroundTask(.appRefresh(MeterHistory.refreshID)) {
                await FiveEggsRuntime.shared.refreshMetersInBackground()
            }
            .backgroundTask(.appRefresh(LaundryLiveActivities.refreshID)) {
                await FiveEggsRuntime.shared.refreshLaundryInBackground()
            }
        #endif
        #if os(macOS)
        MenuBarExtra("五颗蛋", systemImage: "calendar", isInserted: $showCampusMenuBar) {
            CampusMenuBar(source: accountRuntime.session?.companionData)
        }
        .menuBarExtraStyle(.window)
        Settings {
            NavigationStack {
                SettingView(theme: $theme,
                            studentID: accountRuntime.session?.student.studentID, learningCampus: accountRuntime.session?.campus)
            }
            .frame(minWidth: 480, idealWidth: 540, minHeight: 460, idealHeight: 560)
            .environment(accountRuntime.cloudSync)
            .fiveEggsPalette(palette)
            .preferredColorScheme(theme.colorScheme)
        }
        .modelContainer(accountRuntime.accountContainer)
        #endif
    }

    private var mainWindow: some Scene {
        WindowGroup {
            #if DEBUG || FIVE_EGGS_BENCHMARK
            if FiveEggsRuntime.isOfflineTest {
                OfflineBenchmarkView()
            } else {
                accountWindow
            }
            #else
            accountWindow
            #endif
        }
        .modelContainer(accountRuntime.accountContainer)
        #if os(macOS)
        .defaultSize(width: 1080, height: 720)
        #endif
    }

    #if DEBUG || FIVE_EGGS_BENCHMARK
    private struct StartupCacheFixture: View {
        let scenario: String
        @State private var model: TimetableModel?

        var body: some View {
            Group {
                if let model { TimetableView(model: model, onSignOut: {}) }
                else { ProgressView() }
            }
            .task {
                guard model == nil else { return }
                let root = FileManager.default.temporaryDirectory.appending(path: "startup-fixture")
                try? FileManager.default.removeItem(at: root)
                let cache = CampusCache(studentID: "fixture", root: root)
                let term = AcademicTerm(id: "fixture", name: "Fixture")
                let terms = AcademicTermList(terms: [term], selectedTermID: term.id)
                let table = Timetable(term: term, meetings: scenario == "conflicts" ? [
                    CourseMeeting(name: "数字信号处理与系统实验", weekday: .monday, weeks: [6, 7], sections: [1, 2], location: "教三楼 101"),
                    CourseMeeting(name: "数字信号处理与系统实验", weekday: .monday, weeks: [6], sections: [1, 2], location: "教三楼 102"),
                    CourseMeeting(name: "课程设计", weekday: .wednesday, weeks: [6], sections: [1, 2, 5, 6])
                ] : [
                    CourseMeeting(name: "Fixture", weekday: .monday, weeks: [6, 7], sections: [1, 2])
                ])
                let calendar = try! TeachingCalendar(referenceDate: AcademicDate(date: .now), referenceWeek: 6, totalWeeks: 20)
                if scenario != "empty" {
                    let store = TimetableStore(cache: cache)
                    guard await store.save(terms, expected: nil) else { return }
                    if scenario == "corrupt" {
                        guard await cache.write("invalid", key: "timetable.schedule", query: term.id) else { return }
                    } else {
                        guard await store.save(CloudTimetable.Schedule(timetable: table, calendar: calendar), expected: nil) else { return }
                    }
                }
                model = TimetableModel(fetchTerms: {
                    if scenario == "offline" { throw URLError(.notConnectedToInternet) }
                    try await Task.sleep(for: .milliseconds(350))
                    return terms
                }, fetchTimetable: { _ in table }, fetchCalendar: { calendar }, cache: cache)
            }
        }
    }

    private struct DeviceRecoveryFixture: View {
        let id: String
        @State private var waiting: DeviceAttempt.Record?
        @State private var ready: DeviceAttempt.Record?
        @State private var wallet: DeviceAttempt.Record?
        @State private var released = false

        private func slot(_ kind: DeviceAttempt.Kind) throws -> DeviceAttempt {
            guard UUID(uuidString: id) != nil else { throw DeviceAttempt.Failure.unavailable }
            let storage = LaundryAccountStorage(studentID: nil, defaults: .standard)
            return try DeviceAttempt(storage: storage, owner: id, kind: kind, resource: "fixture")
        }

        var body: some View {
            List {
                if let waiting {
                    Section("直饮水设备") {
                        DeviceAttemptWarning(record: waiting) {
                            try slot(.drinking).releaseAfterReview(waiting)
                            self.waiting = nil
                        }
                        Button("查询设备状态") {}
                        Button("结束用水并结算", role: .destructive) {}
                    }
                }
                if let ready {
                    Section("洗衣付款") {
                        DeviceAttemptWarning(record: ready) {
                            try slot(.washer).releaseAfterReview(ready)
                            self.ready = nil
                            released = true
                        }
                    }
                }
                if let wallet { Text(verbatim: wallet.order ?? "missing") }
                if released { Text("可重新操作") }
            }
            .navigationTitle("扫码用机")
            .task {
                do {
                    let water = try slot(.drinking)
                    let washer = try slot(.washer)
                    let payment = try slot(.wallet)
                    if ProcessInfo.processInfo.arguments.contains("-SeedDeviceFixture") {
                        let start = try water.begin()
                        water.finishRequest(start)
                        let order = try washer.begin()
                        washer.finishRequest(order)
                        let record = try payment.begin()
                        defer { payment.finishRequest(record) }
                        try payment.attach("fixture-payment", to: record)
                    }
                    waiting = try water.read()
                    ready = try washer.read()
                    wallet = try payment.read()
                    if !ProcessInfo.processInfo.arguments.contains("-SeedDeviceFixture") {
                        if let wallet { try payment.resolve(wallet) }
                    }
                } catch { AppDebug.log("fixture.device.recoveryFailed") }
            }
        }
    }

    private struct OfflineBenchmarkView: View {
        @State private var boundaryStart = Date.now
        @State private var model = ProcessInfo.processInfo.arguments.contains("-FiveEggsInterruptedFixture")
            ? TimetableModel(fetchTerms: { throw URLError(.cancelled) },
                             fetchTimetable: { _ in throw CancellationError() },
                             fetchCalendar: { throw CancellationError() })
            : TimetableModel.demo
        @State private var fixtureReads = 0
        @State private var reconnectID = 0
        @State private var sampleCode = ""
        private static let gradeFixture: GradeReport = {
            let sample = ReviewSamples.grades(GradeQuery(courseName: ""))
            let records = (1...120).map { index in
                GradeRecord(fields: [
                    GradeField(name: "开课学期", value: "2026-2027-1"),
                    GradeField(name: "课程名称", value: "Course \(index)"),
                    GradeField(name: "成绩", value: String(70 + index % 30)),
                    GradeField(name: "学分", value: "2"),
                    GradeField(name: "课程性质", value: "必修")
                ])
            }
            return GradeReport(query: sample.query, columns: sample.columns, records: records)
        }()
        var body: some View {
            NavigationStack {
                if ProcessInfo.processInfo.arguments.contains("-FiveEggsFreshInstall") {
                    LoginView { _, _, _ in }
                        .modelContainer(for: WUSTAccount.self, inMemory: true)
                        .allowsHitTesting(ProcessInfo.processInfo.arguments.contains("-FiveEggsReviewReset"))
                } else if ProcessInfo.processInfo.arguments.contains("-FiveEggsWatchSettingsFixture") {
                    KeychainSettingsView(sync: FiveEggsRuntime.shared.cloudSync, studentID: "offline-watch-settings")
                        .modelContainer(for: WUSTAccount.self, inMemory: true)
                } else if ProcessInfo.processInfo.arguments.contains("-FiveEggsConfirmationFixture") {
                    let accessible = ProcessInfo.processInfo.arguments.contains("-FiveEggsAccessibleConfirmation")
                    VStack(spacing: 0) {
                        TwoTapConfirmationButton("移除示例", confirmation: "确认移除示例",
                                                 role: .destructive, message: accessible ? "只操作本地示例" : nil) {
                            fixtureReads += 1
                        }
                        // UI automation itself enables accessibility. Isolate the normal tap path here.
                        .environment(\.accessibilityEnabled, accessible)
                        .frame(height: 60)
                        Text(verbatim: "actions=\(fixtureReads)")
                    }
                } else if ProcessInfo.processInfo.arguments.contains("-FiveEggsAcademicStates") {
                    ScrollView {
                        GradeResults(report: GradeReport(query: GradeQuery(courseName: ""), columns: [], records: []), isDemo: true)
                        ExamsTool.emptyFixture
                        ToolIssueView(error: WUSTLoginClientError.teachingSessionUnavailable,
                                      compact: true, reauthenticate: {}, retry: {})
                        ToolIssueView(error: WUSTLoginClientError.notAuthenticated,
                                      compact: true, reauthenticate: {}, retry: {})
                        ToolIssueView(error: WUSTOperation.credits.failure(for: UndergraduateAuthServiceError.systemUnavailable),
                                      compact: true, reauthenticate: {}, retry: {})
                    }
                    .frame(maxWidth: 320)
                    .preferredColorScheme(.light)
                } else if let scenario = ProcessInfo.processInfo.environment["FIVE_EGGS_CACHE_FIXTURE"] {
                    StartupCacheFixture(scenario: scenario)
                } else if let id = ProcessInfo.processInfo.environment["FIVE_EGGS_DEVICE_FIXTURE"] {
                    DeviceRecoveryFixture(id: id)
                } else if ProcessInfo.processInfo.arguments.contains("-FiveEggsMeterDaysFixture") {
                    let samples = (0...6).map { day in
                        MeterSample(date: .now.addingTimeInterval(Double(day - 6) * 86400),
                                    quantity: 74.5 - Double(day) * 5, balance: nil)
                    }
                    MeterStatistics(samples: samples, kind: .airConditioner, color: .cyan).padding()
                } else if ProcessInfo.processInfo.arguments.contains("-FiveEggsMeterHistoryFixture") {
                    let bookmark = try! JSONDecoder().decode(MeterHistory.Bookmark.self, from:
                        Data(#"{"address":"示例宿舍","fields":{"room":"1"}}"#.utf8))
                    let history = MeterHistory(account: "fixture", meter: bookmark, samples: [
                        MeterSample(date: .now.addingTimeInterval(-86400), quantity: 0, balance: 0, measuredBalance: true)
                    ])
                    let row = CampusCardResult.Meter(address: bookmark.address, error: "网络不可用", loading: false, history: history)
                    CampusCardSummary<ReviewCampusCard.Choice>(result: .init(card: 56.78, meters: [row]), selection: .init(),
                        canEdit: false, isDemo: true, load: { _ in [] }, select: { _, _ in })
                } else if ProcessInfo.processInfo.arguments.contains("-FiveEggsCodeFixture") {
                    #if os(iOS)
                    let sample = UIGraphicsImageRenderer(size: CGSize(width: 142, height: 48)).pngData { ctx in
                        UIColor.white.setFill()
                        ctx.fill(CGRect(x: 0, y: 0, width: 142, height: 48))
                        ("DEMO" as NSString).draw(at: CGPoint(x: 20, y: 5), withAttributes:
                            [.font: UIFont.monospacedSystemFont(ofSize: 30, weight: .bold), .foregroundColor: UIColor.black])
                    }
                    LearningSignInCard(title: "希冀") {
                        EducgCodeField(image: sample, code: $sampleCode, refresh: { sampleCode = "" }, submit: {})
                    }.padding()
                    #endif
                } else if ProcessInfo.processInfo.arguments.contains("-FiveEggsReconnectFixture") {
                    List {
                        ToolQuery(query: true, load: { _ in
                            fixtureReads += 1
                            if fixtureReads == 1 { throw WUSTOperation.credits.failure(for: URLError(.notConnectedToInternet)) }
                            return CampusSession.isReconnectRead && !CampusSession.isManualRefresh ? "online" : "wrong"
                        }, restore: { _ in ("cached", false, Date.now.addingTimeInterval(-3600)) }, cacheState: { nil },
                        content: { Text(verbatim: $0) })
                    }
                    .environment(\.toolReconnectID, reconnectID)
                    .toolbar { Button("Reconnect") { reconnectID += 1 } }
                } else if ProcessInfo.processInfo.arguments.contains("-FiveEggsTaskBoundaryFixture") {
                    let task = try! JSONDecoder().decode(EducgTask.self, from: Data("""
                    {"id":"sample","category":"示例课程","kind":"assignment","title":"时间边界测试",
                     "startTime":\(boundaryStart.timeIntervalSinceReferenceDate - 60),
                     "deadline":\(boundaryStart.timeIntervalSinceReferenceDate + 6)}
                    """.utf8))
                    ScrollView { EducgTaskList(rows: [task]).padding() }
                } else if ProcessInfo.processInfo.arguments.contains("-FiveEggsExamFixture") {
                    ExamsTool(campus: nil)
                } else if ProcessInfo.processInfo.arguments.contains("-FiveEggsGradeFixture") {
                    ScrollView { GradeResults(report: Self.gradeFixture, isDemo: true).equatable().padding() }
                } else if ProcessInfo.processInfo.arguments.contains("-FiveEggsPickerFixture") {
                    ElectricityPicker<ReviewCampusCard.Choice>(selection: .init(), isDemo: true, load: { location in
                        guard location != nil else { return [.campus] }
                        fixtureReads += 1
                        guard fixtureReads > 1 else { throw URLError(.notConnectedToInternet) }
                        return [.dorm]
                    }, select: { _, _ in })
                } else if ProcessInfo.processInfo.arguments.contains("-FiveEggsTimeoutFixture") {
                    List {
                        ToolQuery(query: true, load: { _ in
                            fixtureReads += 1
                            if fixtureReads == 1 {
                                try await Task.sleep(for: .seconds(3))
                                return "stale"
                            }
                            return "recovered"
                        }, content: { Text(verbatim: $0) }, responseLimit: .milliseconds(500))
                    }
                } else if ProcessInfo.processInfo.arguments.contains("-FiveEggsDiagnosticFixture") {
                    List {
                        ToolIssueView(error: WUSTOperation.credits.failure(for: URLError(.timedOut)),
                                      compact: false, reauthenticate: {}, retry: {})
                    }
                } else {
                    TimetableView(model: model, onSignOut: {})
                }
            }
        }
    }
    #endif

    private var accountWindow: some View {
            Group {
                if accountRuntime.pendingAgreementID != nil {
                    LegalUpdateView(accept: { accountRuntime.resolveAgreements(accepted: true) },
                                    decline: { accountRuntime.resolveAgreements(accepted: false) })
                } else if let session = accountRuntime.session {
                    StudentTabs(
                        student: session.student,
                        theme: $theme,
                        widgetRoute: $widgetRoute,
                        timetable: session.timetable,
                        campus: session.campus,
                        laundry: session.laundry,
                        cachedAvatar: session.avatar,
                        onReauthenticate: { accountRuntime.requestReauthentication(owner: session.campus) }
                    ) {
                        accountRuntime.signOut()
                    }
                    .id(ObjectIdentifier(session.campus))
                    .onChange(of: session.timetable.customCourseSnapshot()) {
                        session.calendarSync.refresh(automatic: true)
                    }
                    .task(id: scenePhase == .active ? ObjectIdentifier(session.campus) : nil) {
                        if scenePhase == .active {
                            await session.timetable.waitForCachedTimetable()
                            guard !Task.isCancelled else { return }
                            session.calendarSync.refresh(automatic: true)
                            await session.campus.maintainWhileActive()
                        }
                    }
                    .task(id: scenePhase == .active ? ObjectIdentifier(session.campus) : nil) {
                        guard scenePhase == .active else { return }
                        await session.timetable.waitForCachedTimetable()
                        guard !Task.isCancelled else { return }
                        // Leave the initial foreground window to the visible timetable.
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        repeat {
                            await session.campus.campusCard.collectDailyReadings()
                            let next = MeterSample.start(daysAgo: -1)
                            try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow)))
                        } while !Task.isCancelled
                    }
                    .task(id: scenePhase == .active ? ObjectIdentifier(session.campus) : nil) {
                        guard scenePhase == .active else { return }
                        await session.timetable.waitForCachedTimetable()
                        guard !Task.isCancelled else { return }
                        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                        session.campus.prepareLearningSessions()
                        await session.campus.awaitChaoxingSync()
                    }
                    .onChange(of: scenePhase, initial: true) { _, phase in
                        if phase != .inactive { session.campus.setLearningActive(phase == .active) }
                        if phase != .active { session.campus.pauseLearningPreloads() }
                    }
                    .onChange(of: ObjectIdentifier(session.campus)) { _, _ in
                        session.campus.setLearningActive(scenePhase == .active)
                    }
                    .task(id: scenePhase == .active ? ObjectIdentifier(session.campus) : nil) {
                        guard scenePhase == .active else { return }
                        await session.timetable.waitForCachedTimetable()
                        guard !Task.isCancelled else { return }
                        let monitor = NWPathMonitor()
                        defer { monitor.cancel() }
                        for await path in monitor {
                            guard !Task.isCancelled else { return }
                            let weakLink: Bool
                            if #available(iOS 26, macOS 26, visionOS 26, *) {
                                weakLink = path.isUltraConstrained || path.linkQuality == .minimal
                            } else {
                                weakLink = false
                            }
                            session.campus.updatePreloadPath(connected: path.status == .satisfied,
                                                             constrained: path.isConstrained, weakLink: weakLink)
                        }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
                        .receive(on: RunLoop.main)) { _ in
                        if scenePhase == .active { session.campus.resumeLearningPreloads() }
                    }
                    #if !os(iOS)
                    .task(id: scenePhase) {
                        if scenePhase == .active { await accountRuntime.refreshCompanionData() }
                    }
                    #endif
                } else if accountRuntime.didLoadAccount {
                    LoginView(widgetRoute: $widgetRoute) { client, student, cachedAvatar in
                        accountRuntime.openSession(student: student, avatar: cachedAvatar, client: client)
                    }
                } else {
                    ProgressView("正在读取账号")
                }
            }
            #if os(macOS)
            .frame(minWidth: 680, minHeight: 540)
            #endif
            .environment(accountRuntime.cloudSync)
            .fiveEggsPalette(palette)
            .preferredColorScheme(theme.colorScheme)
            #if os(iOS)
            .onChange(of: palette) { accountRuntime.watch.republish() }
            #endif
            .task { accountRuntime.loadSavedAccount() }
            .task(id: scenePhase) {
                AppDebug.log("app.phase=\(scenePhase)")
            }
            .task(id: scenePhase == .active ? (accountRuntime.session?.campus.hasOpenEvaluation ?? false) : nil) {
                guard scenePhase == .active else { return }
                await CampusSpotlight.indexIfNeeded(evaluationOpen: accountRuntime.session?.campus.hasOpenEvaluation == true)
            }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                guard let tool = CampusSpotlight.tool(for: activity) else { return }
                AppDebug.log("spotlight.open tool=\(tool.rawValue)")
                accountRuntime.loadSavedAccount()
                widgetRoute = nil
                accountRuntime.shortcutDestination = .tool(tool)
            }
            .onOpenURL { url in
                #if os(iOS)
                if UJingAlipay.handle(url) { return }
                #endif
                guard let destination = CampusWidgetKind(url: url) else { return }
                AppDebug.log("widget.open")
                accountRuntime.loadSavedAccount()
                widgetRoute = destination
            }
            #if os(iOS)
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                LaundryLiveActivities.resumeCompletionDismissals()
                accountRuntime.loadSavedAccount()
                await accountRuntime.refreshCompanionData()
            }
            #endif
            .alert("网络连接中断", isPresented: Binding(
                get: { accountRuntime.reauthenticationOffline },
                set: { accountRuntime.reauthenticationOffline = $0 }
            )) {} message: {
                Text("请联网后再重新登录。你仍可查看已缓存的内容。")
            }
            .alert("无法退出校园账号", isPresented: Binding(
                get: { accountRuntime.signOutFailed },
                set: { accountRuntime.signOutFailed = $0 }
            )) {}
            .onChange(of: accountRuntime.session?.campus.customExams.entries) {
                Task { await accountRuntime.republishCompanionData() }
            }
            .onChange(of: timetableCampus) { Task { await accountRuntime.republishCompanionData() } }
            .onReceive(NotificationCenter.default.publisher(for: CampusCache.didClear)
                .receive(on: RunLoop.main)) { notification in
                guard let session = accountRuntime.session,
                      notification.object as? String == session.student.studentID,
                      let state = notification.userInfo?["state"] as? CampusCache.State else { return }
                session.campus.learningPreloader.stop()
                session.campus.chaoxingTasks.cancel()
                session.campus.zhihuishu.clearTasks()
                session.campus.weLearn.clearTasks()
                session.campus.pta.clearTasks()
                session.campus.educg.clearTasks()
                Task {
                    await session.timetable.reloadClearedCache(expected: state)
                    await accountRuntime.republishCompanionData()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: CampusCache.didWrite)
                .receive(on: RunLoop.main)) { notification in
                guard let account = notification.object as? String, accountRuntime.session?.student.studentID == account else { return }
                Task {
                    guard accountRuntime.session?.student.studentID == account else { return }
                    await accountRuntime.republishCompanionData()
                }
            }
            #if os(iOS)
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                accountRuntime.loadSavedAccount()
                accountRuntime.watch.refreshWhenActive()
            }
            #endif
            .background { CloudMaintenance(accountRuntime: accountRuntime) }
    }

    // Sync revisions should restart maintenance without rebuilding the account window.
    private struct CloudMaintenance: View {
        let accountRuntime: FiveEggsRuntime
        @Environment(\.scenePhase) private var scenePhase
        @AppStorage(CloudSync.enabledKey) private var cloudSyncEnabled = true

        var body: some View {
            Color.clear
                .allowsHitTesting(false)
                .task(id: CloudTaskID(
                    phase: scenePhase, enabled: cloudSyncEnabled, request: accountRuntime.cloudSync.requestID,
                    didLoadAccount: accountRuntime.didLoadAccount, sessionID: accountRuntime.session.map { ObjectIdentifier($0.campus) }
                )) {
                    guard scenePhase == .active, cloudSyncEnabled, accountRuntime.didLoadAccount else { return }
                    let session = accountRuntime.session
                    await session?.timetable.waitForCachedTimetable()
                    guard !Task.isCancelled, accountRuntime.session?.campus === session?.campus else { return }
                    AppDebug.performance.emitEvent("CloudMaintenanceStarted")
                    await accountRuntime.cloudSync.maintainWhileActive(
                        localAccount: session?.cloudAccount, timetable: session?.timetable, customExams: session?.campus.customExams,
                        laundry: session?.laundry, campusCard: session?.campus.campusCard, cache: session?.campus.cache
                    )
                }
                .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
                    if cloudSyncEnabled { accountRuntime.cloudSync.appleAccountChanged() }
                }
        }
    }
}

#if os(iOS)
@MainActor
enum PhoneOrientation {
    static let storageKey = "iphoneAutoRotation"
    static weak var demoDefaults: UserDefaults? {
        didSet { update() }
    }

    static var supported: UIInterfaceOrientationMask {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return .all }
        return (demoDefaults ?? .standard).bool(forKey: storageKey) ? .allButUpsideDown : .portrait
    }

    static func update() {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes
            where scene.activationState == .foregroundActive {
            for window in scene.windows {
                var controller = window.rootViewController
                while let current = controller {
                    current.setNeedsUpdateOfSupportedInterfaceOrientations()
                    controller = current.presentedViewController
                }
            }
            if supported == .portrait {
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
            }
        }
    }
}

private final class FiveEggsAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        PhoneOrientation.supported
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting session: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = session.configuration
        configuration.delegateClass = FiveEggsSceneDelegate.self
        return configuration
    }
}

private final class FiveEggsSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let item = options.shortcutItem {
            _ = handle(item)
        }
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(handle(shortcutItem))
    }

    private func handle(_ item: UIApplicationShortcutItem) -> Bool {
        guard item.type == "top.listfx.FiveEggs.scanLaundry" else { return false }
        FiveEggsRuntime.shared.laundryScanRequest = UUID()
        return true
    }
}
#endif

@MainActor
@Observable
final class FiveEggsRuntime {
    #if DEBUG || FIVE_EGGS_BENCHMARK
    static let isOfflineTest = ProcessInfo.processInfo.arguments.contains("-FiveEggsOfflineBenchmark")
        || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    #endif
    static let shared = FiveEggsRuntime()
    private static let restoreKey = "restoreCampusSession"
    private(set) var didLoadAccount = false
    private(set) var session: Session?
    let cloudSync = CloudSync()
    private let widgets = CampusWidgetPublisher()
    private(set) var reviewCompanion: CompanionDataSource?

    func beginReviewDemo(timetable: TimetableModel) {
        guard session == nil else { return }
        let source = CompanionDataSource(reviewTimetable: timetable)
        reviewCompanion = source
        widgets.setSource(source)
        #if os(iOS)
        watch.setSource(source)
        #endif
    }

    func endReviewDemo() {
        guard reviewCompanion != nil else { return }
        reviewCompanion = nil
        widgets.setSource(session?.companionData)
        #if os(iOS)
        watch.setSource(session?.companionData)
        Task { await LaundryLiveActivities.stopReviewDemo() }
        #endif
    }

    func setReviewWasherEnd(_ end: Date?) -> Bool {
        guard let reviewCompanion else { return false }
        reviewCompanion.demoWasherEnd = end
        return true
    }

    enum ShortcutDestination: Equatable { case identityCode, tool(CampusTool) }
    var shortcutDestination: ShortcutDestination?
    // In-memory only. Store a destination, never a closure, payment or device request.
    struct LoginReturn {
        private var pending: (String, CampusTool)?

        mutating func remember(_ tool: CampusTool, studentID: String) {
            pending = nil
            guard !studentID.isEmpty else { return }
            switch tool {
            case .grades, .exams, .credits, .training, .secondClass, .notices, .library, .shuttle:
                pending = (studentID, tool)
            default: break
            }
        }

        mutating func consume(studentID: String) -> CampusTool? {
            defer { pending = nil }
            guard let (owner, tool) = pending, owner == studentID,
                  CampusTool.available(signedIn: true, demo: false).contains(tool) else { return nil }
            return tool
        }
    }
    @ObservationIgnored private var loginReturn = LoginReturn()

    var reauthenticationOffline = false
    @ObservationIgnored private var checkingReauthenticationPath = false

    func requestReauthentication(owner: CampusSession, tool: CampusTool? = nil) {
        guard session?.campus === owner, !checkingReauthenticationPath else { return }
        checkingReauthenticationPath = true
        Task { @MainActor in
            defer { checkingReauthenticationPath = false }
            // Take one fresh path sample. Prefetch policy also rejects usable metered links.
            let monitor = NWPathMonitor()
            defer { monitor.cancel() }
            for await path in monitor {
                guard let session, session.campus === owner else { return }
                guard path.status == .satisfied else {
                    reauthenticationOffline = true
                    return
                }
                if let tool { loginReturn.remember(tool, studentID: session.student.studentID) }
                returnToLogin()
                return
            }
        }
    }

    #if os(iOS)
    var laundryScanRequest: UUID?
    @ObservationIgnored lazy var watch = WatchCompanion { [weak self] in self?.loadSavedAccount() }
    #endif

    struct Session {
        let campus: CampusSession
        let student: StudentProfile
        let avatar: Data?
        let timetable: TimetableModel
        let laundry: LaundrySession
        let cloudAccount: CloudAccount?
        let companionData: CompanionDataSource
        let calendarSync: CalendarSync
    }

    let accountContainer: ModelContainer = {
        do {
            return try ModelContainer(
                for: WUSTAccount.self,
                configurations: ModelConfiguration(cloudKitDatabase: .none)
            )
        } catch {
            fatalError("Unable to open the account store: \(error)")
        }
    }()

    #if os(iOS)
    func refreshMetersInBackground() async {
        loadSavedAccount()
        if let session {
            await session.campus.campusCard.collectDailyReadings()
        } else if !didLoadAccount {
            MeterHistory.schedule()
        }
    }

    func refreshLaundryInBackground() async {
        guard !LaundryLiveActivities.trackedOrderIDs(for: nil).isEmpty else { return }
        loadSavedAccount()
        guard let laundry = session?.laundry else {
            // A locked device may still have a pending refresh for the saved account.
            if !didLoadAccount { LaundryLiveActivities.scheduleRefresh(for: nil, afterCheck: true) }
            return
        }
        laundry.restore()
        guard !laundry.trackedOrderIDs.isEmpty else { return }
        await laundry.refreshTrackedOrders()
        if !laundry.closed { LaundryLiveActivities.scheduleRefresh(for: laundry.storage, afterCheck: true) }
    }
    #endif

    private(set) var pendingAgreementID: String?

    func resolveAgreements(accepted: Bool) {
        guard let id = pendingAgreementID else { return }
        if accepted {
            UserDefaults.standard.set(LegalDocument.revisions, forKey: LegalDocument.acceptanceKey)
        } else {
            do {
                try WUSTAccount.clearSignIn(studentID: id, in: accountContainer.mainContext, explicitLogout: false)
                UserDefaults.standard.set(false, forKey: Self.restoreKey)
            } catch {
                signOutFailed = true
                return
            }
        }
        pendingAgreementID = nil
        loadSavedAccount()
    }

    func loadSavedAccount() {
        #if DEBUG || FIVE_EGGS_BENCHMARK
        // Also cover Watch wakes, shortcuts and background tasks during benchmarks.
        guard !Self.isOfflineTest else { return }
        #endif
        guard !didLoadAccount, pendingAgreementID == nil else { return }
        let interval = AppDebug.performance.beginInterval("RestoreAccount", id: AppDebug.performance.makeSignpostID())
        defer { AppDebug.performance.endInterval("RestoreAccount", interval) }
        AppDebug.log("account.restore requested")
        let defaults = UserDefaults.standard
        let shouldRestore = defaults.object(forKey: Self.restoreKey) == nil || defaults.bool(forKey: Self.restoreKey)
        #if os(iOS)
        // A cold Watch Connectivity wake can occur while the phone's account data is locked.
        if shouldRestore, !UIApplication.shared.isProtectedDataAvailable, UIApplication.shared.applicationState != .active {
            return
        }
        #endif
        defer {
            didLoadAccount = pendingAgreementID == nil
            AppDebug.log("account.restore session=\(session != nil) pendingAgreement=\(pendingAgreementID != nil)")
            if didLoadAccount { cloudSync.requestSync() }
            if session == nil {
                widgets.setSource(nil)
                #if os(iOS)
                watch.setSource(nil)
                #endif
            }
        }
        let reserveLegacy = LaundryAccountStorage.needsLegacyOwner(in: defaults)
        guard shouldRestore || reserveLegacy else { return }
        let context = accountContainer.mainContext
        var query = FetchDescriptor<WUSTAccount>(sortBy: [
            SortDescriptor(\WUSTAccount.lastLoginAt, order: .reverse),
            SortDescriptor(\WUSTAccount.studentID)
        ])
        query.fetchLimit = reserveLegacy ? 2 : 1
        // An unavailable store cannot establish ownership. Preserve the old data
        // without granting a later first login access to it.
        let accounts = (try? context.fetch(query)) ?? []
        if reserveLegacy { LaundryAccountStorage.reserveLegacyOwner(accounts, in: defaults) }
        guard shouldRestore, let account = accounts.first else { return }
        let id = account.studentID
        guard UserDefaults.standard.string(forKey: LegalDocument.acceptanceKey) == LegalDocument.revisions else {
            pendingAgreementID = id
            return
        }
        let (student, avatar) = account.restoredPresentation()
        openSession(student: student, avatar: avatar)
    }

    func openSession(student: StudentProfile, avatar: Data?, client: WUSTLoginClient? = nil) {
        reauthenticationOffline = false
        AppDebug.log("session.open restored=\(client == nil)")
        let context = accountContainer.mainContext
        if let session {
            session.calendarSync.stop()
            let sameAccount = session.student.studentID == student.studentID
            session.laundry.close(preservingActivities: sameAccount)
            session.campus.close(preservingZhihuishuConsent: true, replacingSameAccount: sameAccount)
        }
        let campus = CampusSession(studentID: student.studentID, context: context, client: client)
        campus.campusCard.onMeterChange = { [cloudSync] in
            if UserDefaults.standard.bool(forKey: CloudSync.enabledKey) {
                cloudSync.localDataChanged()
            }
        }
        campus.campusCard.onHistoryChange = { [cloudSync, id = student.studentID] in
            if cloudSync.options.syncsHistory(for: id) && UserDefaults.standard.bool(forKey: CloudSync.enabledKey) {
                cloudSync.localDataChanged()
            }
        }
        campus.customExams.onLocalChange = { [cloudSync] in
            if cloudSync.options.customExams == true && UserDefaults.standard.bool(forKey: CloudSync.enabledKey) {
                cloudSync.localDataChanged()
            }
        }
        let timetable = TimetableModel(session: campus) { [cloudSync] in
            if UserDefaults.standard.bool(forKey: CloudSync.enabledKey) { cloudSync.localDataChanged() }
        }
        let laundry = LaundrySession(studentID: student.studentID) { [cloudSync] in
            if UserDefaults.standard.bool(forKey: CloudSync.enabledKey) { cloudSync.localDataChanged() }
        }
        laundry.restore()
        let companionData = CompanionDataSource(campus: campus, timetable: timetable, laundry: laundry)
        session = Session(
            campus: campus,
            student: student,
            avatar: avatar,
            timetable: timetable,
            laundry: laundry,
            cloudAccount: try? WUSTAccount.cloudAccount(studentID: student.studentID, in: context),
            companionData: companionData,
            calendarSync: CalendarSync(timetable: timetable, cache: campus.cache, customExams: campus.customExams)
        )
        if let tool = loginReturn.consume(studentID: student.studentID), client != nil, shortcutDestination == nil {
            shortcutDestination = .tool(tool)
        }
        if client != nil { UserDefaults.standard.set(true, forKey: Self.restoreKey) }
        widgets.setSource(companionData)
        #if os(iOS)
        watch.setSource(companionData)
        if client != nil { watch.refreshWhenActive() }
        #endif
        // Any pass still running for the previous session must stop before it applies or uploads.
        cloudSync.sessionChanged()
    }

    func refreshCompanionData() async {
        #if os(iOS)
        watch.refreshWhenActive()
        #else
        await session?.companionData.refresh(manual: false)
        #endif
    }

    func republishCompanionData() async {
        guard didLoadAccount, let source = session?.companionData else { return }
        await source.refreshCompanionCache()
        guard !Task.isCancelled, session?.companionData === source else { return }
        widgets.republish()
        session?.calendarSync.refresh(automatic: true)
        #if os(iOS)
        watch.republish()
        #endif
    }

    var signOutFailed = false

    func signOut() {
        loginReturn = LoginReturn()
        AppDebug.log("session.signOut")
        guard let session else { return }
        do {
            try WUSTAccount.clearSignIn(studentID: session.student.studentID, in: accountContainer.mainContext)
            endSession(preservingZhihuishuConsent: false)
        } catch {
            signOutFailed = true
        }
    }

    private func returnToLogin() {
        #if DEBUG
        LoginDiagnostics.record("campus reauthentication requested")
        #endif
        endSession(preservingZhihuishuConsent: true)
    }

    private func endSession(preservingZhihuishuConsent: Bool) {
        reauthenticationOffline = false
        shortcutDestination = nil
        session?.calendarSync.stop()
        UserDefaults.standard.set(false, forKey: Self.restoreKey)
        session?.laundry.close()
        session?.campus.close(preservingZhihuishuConsent: preservingZhihuishuConsent)
        session = nil
        widgets.setSource(nil)
        #if os(iOS)
        watch.setSource(nil)
        #endif
        // A pass in flight still holds the old session's models; invalidate it so it cannot
        // write into the signed-out account's cloud record or re-apply data here.
        cloudSync.sessionChanged()
    }
}

struct StudentTabs: View {
    @Environment(\.scenePhase) private var scenePhase
    private let laundry: LaundrySession
    @Binding private var theme: AppTheme
    @Binding private var widgetRoute: CampusWidgetKind?
    @State private var toolRoute: CampusToolsView.Destination?
    private let cachedAvatar: Data?
    @State private var avatar: StudentAvatar?
    @State private var selection: Destination = .timetable
    @State private var showsIdentityCode = false
    /// Secondary verification the background session renewal needs a human to finish.
    @State private var verification: SecondaryVerificationModel?

    private let student: StudentProfile
    private let timetable: TimetableModel
    private let isDemo: Bool
    private let campus: CampusSession?
    private let onReauthenticate: () -> Void
    private let onSignOut: () -> Void

    init(
        student: StudentProfile,
        theme: Binding<AppTheme>,
        widgetRoute: Binding<CampusWidgetKind?> = .constant(nil),
        timetable: TimetableModel,
        campus: CampusSession? = nil,
        laundry: LaundrySession,
        isDemo: Bool = false,
        cachedAvatar: Data? = nil,
        onReauthenticate: (() -> Void)? = nil,
        onSignOut: @escaping () -> Void
    ) {
        self.student = student
        self.timetable = timetable
        self.isDemo = isDemo
        self.campus = campus
        self.laundry = laundry
        self.onReauthenticate = onReauthenticate ?? onSignOut
        self.onSignOut = onSignOut
        _theme = theme
        _widgetRoute = widgetRoute
        self.cachedAvatar = cachedAvatar
    }

    private struct ActivityTaskID: Equatable {
        let phase: ScenePhase
        let orders: Set<String>
    }

    private enum Destination: Hashable {
        case tools
        case timetable
        case profile
    }

    private var tools: some View {
        CampusToolsView(
            theme: $theme,
            campus: campus,
            onReauthenticate: { onReauthenticate() },
            laundry: laundry,
            isDemo: isDemo,
            destination: $toolRoute
        )
    }

    private var profile: some View {
        MeView(student: student, avatar: $avatar, theme: $theme, showsIdentityCode: $showsIdentityCode, campus: campus,
               onReauthenticate: onReauthenticate, onSignOut: onSignOut, isDemo: isDemo)
    }

    private var rootVerification: SecondaryVerificationModel? {
        showsIdentityCode ? nil : campus?.requestedVerification
    }

    private var timetablePage: some View {
        TimetableView(model: timetable, onSignOut: onReauthenticate, learningCampus: campus,
                      companion: {
            let runtime = FiveEggsRuntime.shared
            if isDemo { return runtime.reviewCompanion }
            guard let session = runtime.session, session.timetable === timetable else { return nil }
            return session.companionData
        }, openTool: { tool in
            selection = .tools
            toolRoute = .tool(tool)
        })
    }

    @ViewBuilder
    private var navigation: some View {
        #if os(macOS)
        Group {
            switch selection {
            case .tools: tools
            case .timetable: timetablePage
            case .profile: profile
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 4) {
                    navigationButton("课表", icon: "calendar", isSelected: selection == .timetable,
                                     shortcut: "1") { selection = .timetable }
                    navigationButton("工具", icon: "square.grid.2x2", isSelected: selection == .tools,
                                     shortcut: "2") { selection = .tools }
                    navigationButton("我", icon: "person.crop.circle", isSelected: selection == .profile,
                                     shortcut: "3") { selection = .profile }
                }
                .padding(4)
                .background(.regularMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(Color.fiveEggsSeparator.opacity(0.38)) }
                .fixedSize()
            }
        }
        #else
        TabView(selection: $selection) {
            Tab("工具", systemImage: "square.grid.2x2", value: .tools) { tools }
            Tab("课表", systemImage: "calendar", value: .timetable) { timetablePage }
            Tab("我", systemImage: "person.crop.circle", value: .profile) { profile }
        }
        #endif
    }

    #if os(macOS)
    private func navigationButton(_ title: LocalizedStringKey, icon: String, isSelected: Bool,
                                  shortcut: KeyEquivalent, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).accessibilityHidden(true)
                Text(title)
            }
            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
            .padding(.vertical, 5)
            .padding(.horizontal, 13)
            .background(isSelected ? Color.accentColor.opacity(0.15) : .clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(shortcut, modifiers: .command)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
    #endif

    var body: some View {
        navigation
        #if DEBUG
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-previewCampusCard") {
                selection = .tools
                toolRoute = .tool(.campusCard)
            }
        }
        #endif
        .sheet(item: $verification) { model in
            SecondaryVerificationView(model: model)
        }
        .onChange(of: selection, initial: true) {
            AppDebug.log("navigation.tab=\(selection)")
        }
        .onChange(of: rootVerification?.id, initial: true) {
            verification = rootVerification
        }
        .task {
            guard let cachedAvatar, avatar == nil else { return }
            let image = await StudentAvatar.decode(cachedAvatar)
            guard !Task.isCancelled, avatar == nil else { return }
            avatar = image
        }
        .onChange(of: widgetRoute, initial: true) {
            guard let route = widgetRoute else { return }
            switch route {
            case .timetable:
                toolRoute = nil
                selection = .timetable
            case .exams:
                selection = .tools
                toolRoute = .tool(.exams)
            case .laundry:
                selection = .tools
                toolRoute = .tool(.laundry)
            }
            widgetRoute = nil
        }
        .onChange(of: FiveEggsRuntime.shared.shortcutDestination, initial: true) {
            let runtime = FiveEggsRuntime.shared
            guard let destination = runtime.shortcutDestination else { return }
            runtime.shortcutDestination = nil
            switch destination {
            case .identityCode:
                selection = .profile
                showsIdentityCode = true
            case .tool(let tool):
                showsIdentityCode = false
                selection = .tools
                toolRoute = .tool(tool)
            }
        }
        #if os(iOS)
        .onChange(of: FiveEggsRuntime.shared.laundryScanRequest, initial: true) {
            guard let request = FiveEggsRuntime.shared.laundryScanRequest else { return }
            selection = .tools
            toolRoute = .scanLaundry(request)
            FiveEggsRuntime.shared.laundryScanRequest = nil
        }
        .onChange(of: scenePhase) { _, phase in
            // openSession restored the credentials. Order changes only restart polling.
            if phase == .active, !isDemo { laundry.restore() }
        }
        .task(id: ActivityTaskID(phase: scenePhase, orders: laundry.trackedOrderIDs)) {
            guard !isDemo else { return }
            if scenePhase == .background, !laundry.closed { LaundryLiveActivities.scheduleRefresh(for: laundry.storage) }
            if scenePhase == .active { await laundry.maintainActivities() }
        }
        #endif
    }
}
