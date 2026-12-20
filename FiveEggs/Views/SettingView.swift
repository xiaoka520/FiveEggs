//
//  SettingView.swift
//  FiveEggs
//
//  Created by 曹恩铭 on 2026/11/28.
//

import Combine
import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

enum AppTheme: String, CaseIterable {
    case system
    case light
    case dark

    var title: LocalizedStringKey {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

struct SettingView: View {
    @Binding var theme: AppTheme
    var cache: CampusCache? = nil
    var studentID: String? = nil
    var learningCampus: CampusSession? = nil
    @Environment(ReviewDemoState.self) private var review: ReviewDemoState?
    @Environment(\.openURL) private var openURL
    @Environment(CloudSync.self) private var cloudSync: CloudSync?
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppPalette.storageKey) private var palette: AppPalette = .single
    @AppStorage(TimetableCampus.storageKey) private var campus = TimetableCampus.huangjiahu
    @AppStorage(TimetableWeekGrid.currentCourseHDRKey) private var currentCourseHDR = TimetableWeekGrid.currentCourseHDRDefault
    @AppStorage(CampusNetworkPreference.silentLoginKey) private var silentLogin = CampusNetworkPreference.SilentLogin.automatic
    @AppStorage(VerificationPreference.storageKey) private var verificationPreference = VerificationPreference.sms
    #if os(iOS)
    @AppStorage(LaundryLiveActivities.autoStartKey) private var autoStartLiveActivity = true
    #endif

    @State private var credentialAvailability: (studentID: String, hasPasskey: Bool, hasOTP: Bool)?
    @State private var learningLogin: CampusTool?
    @State private var showConsent = false
    @State private var manualAfterConsent = false
    @State private var automaticLogin = false
    @State private var loginFailed = false

    @State private var credentialRevision = 0

    private struct CredentialRefresh: Equatable {
        let studentID: String?
        let revision: Int
        let phase: ScenePhase
    }

    private var silentLoginOptions: [CampusNetworkPreference.SilentLogin]? {
        if let review {
            return CampusNetworkPreference.SilentLogin.options(hasPasskey: review.passkeyConfigured, hasOTP: review.tokenConfigured)
        }
        guard let availability = credentialAvailability, availability.studentID == studentID else { return nil }
        return CampusNetworkPreference.SilentLogin.options(hasPasskey: availability.hasPasskey, hasOTP: availability.hasOTP)
    }

    @ViewBuilder private var silentLoginRow: some View {
        let currentOptions = silentLoginOptions
        if let options = currentOptions, options.count > 1 {
            Picker("静默登录", selection: Binding(
                get: { options.contains(silentLogin) ? silentLogin : .automatic },
                set: { silentLogin = $0 }
            )) {
                ForEach(options) { option in
                    Text(LocalizedStringKey(option.title)).tag(option)
                }
            }
            .pickerStyle(.menu)
        } else if let options = currentOptions {
            LabeledContent("静默登录") {
                Text(LocalizedStringKey(options.first?.title ?? "未配置"))
            }
        } else {
            LabeledContent("静默登录") { ProgressView().controlSize(.small) }
        }
    }

    private func refreshCredentialAvailability() async {
        guard review == nil, let studentID else { return }
        let hasPasskey = (try? SchoolPasskey.silentBinding(studentID: studentID)) != nil
        let hasOTP = await CampusNetworkPreference.hasConfirmedOTP(studentID: studentID)
        guard !Task.isCancelled else { return }
        credentialAvailability = (studentID, hasPasskey, hasOTP)
    }

    private func syncedPreference<Value: Equatable>(_ binding: Binding<Value>, field: CloudPreferences.Field) -> Binding<Value> {
        Binding {
            binding.wrappedValue
        } set: { value in
            guard binding.wrappedValue != value else { return }
            binding.wrappedValue = value
            if review == nil {
                CloudPreferences.touch(field)
                cloudSync?.requestSync()
            }
        }
    }

    var body: some View {
        Form {
            if let studentID {
                Section("校园账号") {
                    NavigationLink {
                        PasskeySettingsView(studentID: studentID).id(studentID)
                            .onDisappear { credentialRevision += 1 }
                    } label: {
                        Label("学校通行密钥", systemImage: "person.badge.key")
                    }
                    NavigationLink {
                        if let review { ReviewOTPSettingsView(review: review) }
                        else {
                            OTPSettingsView(studentID: studentID).id(studentID)
                                .onDisappear { credentialRevision += 1 }
                        }
                    } label: {
                        Label("安全令牌（OTP）", systemImage: "key.horizontal")
                    }
                    Picker("验证码发送方式", selection: $verificationPreference) {
                        ForEach(VerificationPreference.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.menu)
                    silentLoginRow
                }
            }

            if review != nil || learningCampus != nil {
                LearningAccountSection(
                    campus: learningCampus, review: review, login: $learningLogin,
                    showConsent: $showConsent, automaticLogin: $automaticLogin, loginFailed: $loginFailed
                )
                    .id(learningCampus.map(ObjectIdentifier.init))
            }

            Section("外观") {
                Picker("界面外观", selection: syncedPreference($theme, field: .theme)) {
                    ForEach(AppTheme.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.menu)
            }

            Section("主题配色") {
                Button {
                    syncedPreference($palette, field: .palette).wrappedValue = .single
                } label: {
                    HStack {
                        PaletteSwatch(palette: .single)
                        Text("单色")
                        Spacer()
                        Text(AppPalette.single.presetName)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if palette == .single { PaletteCheckmark() }
                    }
                    .frame(minHeight: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityInputLabels([Text("单色"), Text(AppPalette.single.presetName)])
                .accessibilityAddTraits(palette == .single ? .isSelected : [])

                NavigationLink {
                    PalettePresetList(selection: syncedPreference($palette, field: .palette))
                } label: {
                    HStack {
                        if palette != .single {
                            PaletteSwatch(palette: palette)
                        } else {
                            Image(systemName: "circle.lefthalf.filled")
                                .frame(width: 22, height: 22)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        Text("双色")
                        if palette != .single {
                            Spacer()
                            Text(palette.presetName)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(minHeight: 28)
                }
                .accessibilityInputLabels([Text("双色"), Text("双色预设")])
            }

            Section {
                Picker("默认作息校区", selection: syncedPreference($campus, field: .campus)) {
                    ForEach(TimetableCampus.allCases) { campus in
                        Text("\(String(localized: String.LocalizationValue(campus.title)))校区").tag(campus)
                    }
                }
                .pickerStyle(.menu)

                if #available(iOS 26.0, macOS 26.0, tvOS 26.0, visionOS 26.0, *) {
                    Toggle("\"上课中\"使用 HDR", isOn: syncedPreference($currentCourseHDR, field: .currentCourseHDR))
                }
            } header: {
                Text("课表")
            } footer: {
                Text("用于判断课程是否正在进行。课程地点注明校区时，以该校区的作息为准。")
            }

            #if os(iOS)
            Section {
                Toggle("自动启动实时活动", isOn: syncedPreference($autoStartLiveActivity, field: .autoStartLiveActivity))
                    .onChange(of: autoStartLiveActivity) { _, enabled in
                        guard !enabled else { return }
                        if review != nil { Task { await LaundryLiveActivities.stopReviewDemo() } }
                        else { Task { await LaundryLiveActivities.stop() } }
                    }
            } header: {
                Text("饮水洗衣")
            } footer: {
                Text(LaundryLiveActivities.enabled
                     ? "存在洗涤任务时启动实时活动以显示进度；关闭后可在订单卡片中手动添加。"
                     : "当前设备未开启实时活动，可在系统设置中为「五颗蛋」开启。")
            }
            #endif

            Section {
                Button {
                    #if os(macOS)
                    let address = "x-apple.systempreferences:com.apple.Localization-Settings.extension"
                    #else
                    let address = UIApplication.openSettingsURLString
                    #endif
                    if let url = URL(string: address) { openURL(url) }
                } label: {
                    Label("App 语言", systemImage: "globe")
                }
            } footer: {
                #if os(macOS)
                Text("在系统设置的「语言与地区」中，为「五颗蛋」选择语言。")
                #else
                Text("在系统设置的「五颗蛋」页面中选择语言。")
                #endif
            }

            Section {
                NavigationLink("网络设置") {
                    if review != nil { ReviewNetworkSettingsView() }
                    else { NetworkSettingsView() }
                }
            }

            if let review {
                Section {
                    NavigationLink("iCloud 同步") { ReviewCloudSettingsView(review: review) }
                    NavigationLink("缓存设置") { ReviewCacheSettingsView(review: review) }
                    NavigationLink("体验二次验证") {
                        ReviewVerificationLauncher(review: review)
                    }
                } footer: { Text("演示设置独立保存，退出演示后清除，不修改真实账号或同步真实数据。") }
            } else if let cloudSync {
                Section {
                    NavigationLink {
                        CloudSyncSettingsView(sync: cloudSync, studentID: studentID, pta: learningCampus?.pta, educg: learningCampus?.educg)
                            .onDisappear { credentialRevision += 1 }
                    } label: {
                        Label("iCloud 同步", systemImage: "icloud")
                    }
                }
            }

            if let cache {
                Section {
                    NavigationLink("缓存设置") {
                        CacheSettingsView(cache: cache, sync: cloudSync ?? CloudSync())
                    }
                }
            }
        }
        .task(id: CredentialRefresh(studentID: studentID, revision: credentialRevision, phase: scenePhase)) {
            if scenePhase == .active { await refreshCredentialAvailability() }
        }
        .fiveEggsSettingsForm()
        // Keep presentation independent of Form rows changing as platforms finish signing in.
        .sheet(isPresented: $showConsent, onDismiss: {
            LearningLoginRetry.log("zhihuishu", "consentSheetDismissed")
            if manualAfterConsent {
                manualAfterConsent = false
                learningLogin = .zhihuishu
            }
        }) {
            ZhihuishuConsentSheet {
                guard let campus = learningCampus else { return }
                campus.zhihuishu.grantAutomaticLogin()
                showConsent = false
                automaticLogin = true
            } onCancel: { showConsent = false } onManual: {
                manualAfterConsent = true
                showConsent = false
            }
            .onAppear { LearningLoginRetry.log("zhihuishu", "consentSheetPresented") }
        }
        .task(id: automaticLogin) {
            guard automaticLogin, let campus = learningCampus else { return }
            defer { automaticLogin = false }
            do {
                guard let password = try campus.teachingPasswordForZhihuishuAfterConsent() else {
                    loginFailed = true
                    return
                }
                try await campus.zhihuishu.signInWithConsent(password: password)
            } catch {
                if !Task.isCancelled {
                    LearningLoginRetry.log("zhihuishu", "consentLoginFailed", error: error)
                    loginFailed = true
                }
            }
        }
        .sheet(item: $learningLogin) { platform in
            if let campus = learningCampus {
                LearningSignInSheet(onCancel: { learningLogin = nil }) {
                    switch platform {
                    case .pta: PTASignIn(session: campus.pta)
                    case .educg: EducgSignIn(session: campus.educg)
                    case .weLearn: WeLearnSignIn(session: campus.weLearn)
                    case .zhihuishu: ZhihuishuSignIn(session: campus.zhihuishu)
                    default: EmptyView()
                    }
                }
                .onChange(of: campus.isLearningSignedIn(platform)) { _, connected in
                    if connected { learningLogin = nil }
                }
            }
        }
        .onChange(of: learningCampus.map(ObjectIdentifier.init)) { _, _ in
            manualAfterConsent = false
            showConsent = false
            automaticLogin = false
            loginFailed = false
            learningLogin = nil
        }
        .navigationTitle("设置")
        .fiveEggsInlineTitle()
    }
}

private struct PalettePresetList: View {
    @Binding var selection: AppPalette

    var body: some View {
        List(AppPalette.twoColorPresets, id: \.self) { preset in
            Button {
                selection = preset
            } label: {
                HStack(spacing: 12) {
                    PaletteSwatch(palette: preset)
                    Text(preset.presetName)
                    Spacer()
                    if selection == preset { PaletteCheckmark() }
                }
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selection == preset ? .isSelected : [])
        }
        .fiveEggsGroupedList()
        .navigationTitle("双色预设")
        .fiveEggsInlineTitle()
    }
}

private struct PaletteSwatch: View {
    let palette: AppPalette

    var body: some View {
        let colors = palette.swatch
        Circle()
            .fill(LinearGradient(
                stops: [
                    .init(color: colors.light, location: 0.5),
                    .init(color: colors.dark, location: 0.5),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ))
            .overlay { Circle().strokeBorder(Color.fiveEggsSeparator, lineWidth: 1) }
            .frame(width: 22, height: 22)
            .accessibilityHidden(true)
    }
}

private struct PaletteCheckmark: View {
    var body: some View {
        Image(systemName: "checkmark")
            .foregroundStyle(.tint)
            .accessibilityHidden(true)
    }
}

struct CacheSettingsView: View {
    let cache: CampusCache
    let sync: CloudSync
    @State private var latestCacheDate: Date?
    @State private var cacheClearResult: LocalizedStringKey?
    @State private var cacheRevision = 0
    @State private var pendingCloudClear = false

    var body: some View {
        Form {
            LabeledContent("最近缓存时间") {
                if let latestCacheDate {
                    Text(latestCacheDate, format: .dateTime.year().month().day().hour().minute().second())
                } else {
                    Text("暂无缓存")
                }
            }

            Section {
                if pendingCloudClear {
                    Label("本机已清理，等待同步", systemImage: "icloud.and.arrow.up")
                        .foregroundStyle(.secondary)
                }
                TwoTapConfirmationButton("清理缓存", confirmation: "再次点击清理缓存", systemImage: "trash", role: .destructive,
                                         message: "清除当前账号的校园数据缓存，保留登录状态和自建课程。") {
                    Task {
                        do {
                            try await cache.clear()
                            cacheClearResult = "缓存已清理"
                        } catch { cacheClearResult = "无法清理缓存" }
                        latestCacheDate = await cache.latestWriteDate()
                        cacheRevision += 1
                    }
                }
                if UserDefaults.standard.bool(forKey: CloudSync.enabledKey) {
                    if sync.options.caches || sync.options.timetable {
                        Button("从 iCloud 恢复缓存", systemImage: "icloud.and.arrow.down") {
                            Task {
                                do {
                                    try await cache.restoreFromCloud()
                                    sync.requestSync()
                                    cacheClearResult = "将在下次同步时恢复"
                                } catch { cacheClearResult = "无法恢复缓存" }
                            }
                        }
                        .disabled(pendingCloudClear)
                    }
                    TwoTapConfirmationButton("清理所有同步缓存", confirmation: "再次点击清理所有同步缓存", systemImage: "trash.slash", role: .destructive,
                                             message: "删除本机及 iCloud 上的缓存，其他设备上已同步的缓存也会失效。自建课程、登录状态和设置不受影响。") {
                        Task {
                            do {
                                try await cache.clearAllSynced()
                                sync.requestSync()
                                cacheClearResult = "本机已清理，等待同步"
                            } catch { cacheClearResult = "无法清理缓存" }
                            latestCacheDate = await cache.latestWriteDate()
                            cacheRevision += 1
                        }
                    }
                }
            } footer: {
                Text("清理缓存只删除本机缓存，已同步到 iCloud 的内容仍然保留；之后不会自动下载回来，需要时可以手动恢复。清理所有同步缓存会提交删除请求。iCloud 确认后，其他设备会在下次同步时清除旧缓存。")
            }
        }
        .alert(cacheClearResult ?? "", isPresented: Binding(
            get: { cacheClearResult != nil },
            set: { if !$0 { cacheClearResult = nil } }
        )) {
            Button("好", role: .cancel) {}
        }
        .task(id: cacheRevision) {
            latestCacheDate = await cache.latestWriteDate()
            let state = await cache.state()
            if let metadata = try? await cache.syncMetadata(expected: state) {
                pendingCloudClear = metadata.pendingClear != nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: CampusCache.didWrite)
            .receive(on: RunLoop.main)) { notification in
            guard notification.object as? String == cache.studentID else { return }
            cacheRevision += 1
        }
        .fiveEggsSettingsForm()
        .navigationTitle("缓存设置")
        .fiveEggsInlineTitle()
    }
}

struct NetworkSettingsView: View {
    var onChange: () -> Void = {}

    var body: some View {
        Form {
            Section {
                CampusIPv6Toggle(onChange: onChange)
            } header: {
                Text("教务网络")
            } footer: {
                Text("默认使用 IPv4。开启后由系统选择 IPv4 或 IPv6，下次登录时生效。")
            }
        }
        .fiveEggsSettingsForm()
        .navigationTitle("网络设置")
        .fiveEggsInlineTitle()
    }
}

struct CampusIPv6Toggle: View {
    @AppStorage(CampusNetworkPreference.allowsIPv6Key) private var allowsIPv6 = false
    var onChange: () -> Void = {}

    var body: some View {
        Toggle("允许教务连接使用 IPv6", isOn: $allowsIPv6)
            .onChange(of: allowsIPv6) { _, _ in onChange() }
    }
}

#Preview {
    @Previewable @State var theme: AppTheme = .system
    @Previewable @AppStorage(AppPalette.storageKey) var palette: AppPalette = .single
    NavigationStack {
        SettingView(theme: $theme)
    }
    .fiveEggsPalette(palette)
    .preferredColorScheme(theme.colorScheme)
}
