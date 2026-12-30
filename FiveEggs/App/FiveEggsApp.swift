//
//  FiveEggsApp.swift
//  FiveEggs
//
//  Created by 曹恩铭 on 2026/11/27.
//

import UserNotifications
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
    @AppStorage(CloudSync.enabledKey) private var cloudSyncEnabled = true
    @State private var accountRuntime = FiveEggsRuntime.shared
    @State private var widgetRoute: CampusWidgetKind?
    @AppStorage(TimetableCampus.storageKey) private var timetableCampus: TimetableCampus = .huangjiahu

    init() {
        AppDebug.start()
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
        let studentID: String?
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
                        onReauthenticate: accountRuntime.returnToLogin
                    ) {
                        accountRuntime.signOut()
                    }
                    .onChange(of: session.timetable.customCourseSnapshot()) {
                        session.calendarSync.refresh(automatic: true)
                    }
                    .task(id: scenePhase) {
                        if scenePhase == .active {
                            session.calendarSync.refresh(automatic: true)
                            await session.campus.maintainWhileActive()
                        }
                    }
                    .task(id: scenePhase == .active ? ObjectIdentifier(session.campus) : nil) {
                        guard scenePhase == .active else { return }
                        repeat {
                            await session.campus.campusCard.collectDailyReadings()
                            let next = MeterSample.start(daysAgo: -1)
                            try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow)))
                        } while !Task.isCancelled
                    }
                    .task(id: scenePhase == .active ? ObjectIdentifier(session.campus) : nil) {
                        if scenePhase == .active { await session.campus.awaitChaoxingSync() }
                    }
                    .onChange(of: scenePhase, initial: true) { _, phase in
                        if phase != .inactive { session.campus.setLearningActive(phase == .active) }
                        if phase == .active {
                            session.campus.reloadLearningSync()
                            session.campus.resumeLearningPreloads()
                        }
                        else { session.campus.learningPreloader.pause() }
                    }
                    .onChange(of: ObjectIdentifier(session.campus)) { _, _ in
                        session.campus.setLearningActive(scenePhase == .active)
                        if scenePhase == .active { session.campus.resumeLearningPreloads() }
                    }
                    .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
                        .receive(on: RunLoop.main)) { _ in
                        if ProcessInfo.processInfo.isLowPowerModeEnabled { session.campus.learningPreloader.pause() }
                        else if scenePhase == .active { session.campus.resumeLearningPreloads() }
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
                .receive(on: RunLoop.main)) { _ in
                Task { await accountRuntime.republishCompanionData() }
            }
            #if os(iOS)
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                accountRuntime.loadSavedAccount()
                accountRuntime.watch.refreshWhenActive()
            }
            #endif
            .task(id: CloudTaskID(
                phase: scenePhase, enabled: cloudSyncEnabled, request: accountRuntime.cloudSync.requestID,
                didLoadAccount: accountRuntime.didLoadAccount, studentID: accountRuntime.session?.student.studentID
            )) {
                guard scenePhase == .active, cloudSyncEnabled, accountRuntime.didLoadAccount else { return }
                let session = accountRuntime.session
                await accountRuntime.cloudSync.maintainWhileActive(
                    localAccount: session?.cloudAccount, timetable: session?.timetable, customExams: session?.campus.customExams,
                    laundry: session?.laundry, campusCard: session?.campus.campusCard, cache: session?.campus.cache
                )
            }
            .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
                if cloudSyncEnabled { accountRuntime.cloudSync.appleAccountChanged() }
            }
        }
        .modelContainer(accountRuntime.accountContainer)
        #if os(macOS)
        .defaultSize(width: 1080, height: 720)
        #endif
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
    #if os(iOS)
    var laundryScanRequest: UUID?
    @ObservationIgnored lazy var watch = WatchCompanion { [weak self] in self?.loadSavedAccount() }
    #endif

    struct Session {
        let campus: CampusSession
        let student: StudentProfile
        let avatar: StudentAvatar?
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
        guard !didLoadAccount, pendingAgreementID == nil else { return }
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
        let student = (try? WUSTAccount.cachedProfile(studentID: id, in: context))
            ?? StudentProfile(studentID: id)
        let avatar = try? WUSTAccount.cachedAvatar(studentID: id, in: context)
        openSession(student: student, avatar: avatar)
    }

    func openSession(student: StudentProfile, avatar: Data?, client: WUSTLoginClient? = nil) {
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
                cloudSync.requestSync()
            }
        }
        campus.campusCard.onHistoryChange = { [cloudSync, id = student.studentID] in
            if cloudSync.options.syncsHistory(for: id) && UserDefaults.standard.bool(forKey: CloudSync.enabledKey) {
                cloudSync.requestSync()
            }
        }
        campus.customExams.onLocalChange = { [cloudSync] in
            if cloudSync.options.customExams == true && UserDefaults.standard.bool(forKey: CloudSync.enabledKey) {
                cloudSync.requestSync()
            }
        }
        campus.prepareLearningSessions()
        let timetable = TimetableModel(session: campus) { [cloudSync] in
            if UserDefaults.standard.bool(forKey: CloudSync.enabledKey) { cloudSync.requestSync() }
        }
        let laundry = LaundrySession(studentID: student.studentID) { [cloudSync] in
            if UserDefaults.standard.bool(forKey: CloudSync.enabledKey) { cloudSync.requestSync() }
        }
        laundry.restore()
        let companionData = CompanionDataSource(campus: campus, timetable: timetable, laundry: laundry)
        session = Session(
            campus: campus,
            student: student,
            avatar: StudentAvatar(data: avatar),
            timetable: timetable,
            laundry: laundry,
            cloudAccount: try? WUSTAccount.cloudAccount(studentID: student.studentID, in: context),
            companionData: companionData,
            calendarSync: CalendarSync(timetable: timetable, cache: campus.cache, customExams: campus.customExams)
        )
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
        guard didLoadAccount else { return }
        await session?.companionData.refreshCompanionCache()
        widgets.republish()
        session?.calendarSync.refresh(automatic: true)
        #if os(iOS)
        watch.republish()
        #endif
    }

    var signOutFailed = false

    func signOut() {
        AppDebug.log("session.signOut")
        guard let session else { return }
        do {
            try WUSTAccount.clearSignIn(studentID: session.student.studentID, in: accountContainer.mainContext)
            endSession(preservingZhihuishuConsent: false)
        } catch {
            signOutFailed = true
        }
    }

    func returnToLogin() {
        #if DEBUG
        LoginDiagnostics.record("campus reauthentication requested")
        #endif
        endSession(preservingZhihuishuConsent: true)
    }

    private func endSession(preservingZhihuishuConsent: Bool) {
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
        cachedAvatar: StudentAvatar? = nil,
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
        _avatar = State(initialValue: cachedAvatar)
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
        .task(id: ActivityTaskID(phase: scenePhase, orders: laundry.trackedOrderIDs)) {
            guard !isDemo else { return }
            laundry.restore()
            if scenePhase == .background, !laundry.closed { LaundryLiveActivities.scheduleRefresh(for: laundry.storage) }
            if scenePhase == .active { await laundry.maintainActivities() }
        }
        #else
        .task { if !isDemo { laundry.restore() } }
        #endif
    }
}
