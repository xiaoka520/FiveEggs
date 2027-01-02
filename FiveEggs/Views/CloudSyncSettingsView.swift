import SwiftData
import SwiftUI

struct CloudSyncSettingsView: View {
    let sync: CloudSync
    let studentID: String?
    @AppStorage(CloudSync.enabledKey) private var enabled = true
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Form {
            Section {
                Toggle("打开 iCloud 同步", isOn: Binding(
                    get: { enabled },
                    set: { value in
                        enabled = value
                        if !value { sync.reset() } else { sync.requestSync() }
                    }
                ))
                if enabled {
                    LabeledContent("同步状态") {
                        Text(status)
                            .foregroundStyle(.secondary)
                    }
                    Button("立即同步") { sync.requestSync() }
                        .disabled(sync.status == .syncing && scenePhase == .active)
                }
            } footer: {
                Text("使用同一 Apple 账户的设备之间同步下面的内容。新设备仍需登录校园账号。")
            }

            if enabled {
                Section {
                    Toggle("学校课表与教学日历", isOn: optionBinding(\.timetable))
                    Toggle("自定义课程", isOn: Binding(
                        get: { sync.options.customCourses ?? sync.options.timetable },
                        set: { sync.options.customCourses = $0 }
                    ))
                    Toggle("自定义考试", isOn: Binding(
                        get: { sync.options.customExams == true },
                        set: { sync.options.customExams = $0 }
                    ))
                } header: {
                    Text("课表与考试")
                } footer: {
                    Text("自定义考试包含考场和座位号。")
                }
                Section("校园生活") {
                    if studentID != nil { MeterSyncToggle(studentID: studentID) }
                    Toggle("物联网设备账户（胖乖生活、U净）", isOn: optionBinding(\.laundryAccount))
                }
                Section("应用数据") {
                    Toggle(isOn: optionBinding(\.preferences)) {
                        Text("设置")
                        Text("外观、主题配色、默认作息校区和实时活动开关")
                    }
                    Toggle(isOn: optionBinding(\.caches)) {
                        Text("缓存内容")
                        Text("最近查询的成绩、学分、考试等数据")
                    }
                }
            }
        }
        .fiveEggsSettingsForm()
        .navigationTitle("iCloud 同步")
        .onAppear { AppDebug.log("screen.open iCloud 同步") }
        .fiveEggsInlineTitle()
    }

    private func optionBinding(_ keyPath: WritableKeyPath<CloudSyncOptions, Bool>) -> Binding<Bool> {
        Binding(
            get: { sync.options[keyPath: keyPath] },
            set: { value in
                var options = sync.options
                if keyPath == \.timetable, options.customCourses == nil { options.customCourses = options.timetable }
                options[keyPath: keyPath] = value
                sync.options = options
            }
        )
    }

    private var status: LocalizedStringKey {
        switch sync.status {
        case .waiting: "等待同步"
        case .syncing: "正在同步"
        case .current: "已同步"
        case .unavailable: "iCloud 不可用"
        case .accountChanged: "Apple 账户已更换，请重新开启同步"
        case .quotaExceeded: "iCloud 空间不足，请释放空间后重试"
        case .offline: "暂时无法连接 iCloud，请检查网络"
        case .serverRejected: "iCloud 服务器拒绝请求，稍后自动重试"
        case .laundryKeyUnavailable: "等待 iCloud 钥匙串同步物联网账户密钥"
        case .failed: "同步失败，稍后自动重试"
        }
    }
}

struct KeychainSettingsView: View {
    let sync: CloudSync
    var studentID: String? = nil
    var campus: CampusSession? = nil
    @State private var renewalEnabled = false
    @State private var otpSyncEnabled = false
    @Environment(\.modelContext) private var modelContext
    @State private var cardEnabled = false
    @State private var cardError: String?
    @State private var removeCard = false
    @State private var hasCloudCard = false
    @State private var learningEnabled = false
    @State private var learningFailed = false
    @State private var removeLearning = false
    @State private var otpSyncFailed = false
    #if os(iOS)
    @ObservedObject private var watch = FiveEggsRuntime.shared.watch
    #endif
    @State private var passkeySyncEnabled = true
    @State private var passkeySyncFailed = false

    var body: some View {
        Form {
            if let studentID {
                Section {
                    Toggle("一卡通", isOn: Binding(
                        get: { cardEnabled },
                        set: { enabled in
                            do {
                                let cardSync = CampusCardSync(studentID: studentID)
                                try cardSync.setEnabled(enabled)
                                cardEnabled = cardSync.enabled
                                hasCloudCard = !cardEnabled && cardSync.hasSyncedLogin
                                sync.requestSync()
                                if campus?.studentID == studentID { campus?.campusCard.syncSettingChanged() }
                            } catch CampusCardSync.SyncError.accountConflict {
                                cardError = String(localized: "本机与云端的一卡通账号不同，未覆盖任何凭据。")
                            } catch {
                                cardError = String(localized: "无法更改一卡通钥匙串同步，请稍后重试。")
                            }
                        }
                    ))
                    .accessibilityIdentifier("cloud.campusCard")
                    .disabled(campus?.campusCard.savingDefault == true || campus?.campusCard.restoring == true)
                    if !cardEnabled && hasCloudCard {
                        Button("删除已同步的一卡通凭据", role: .destructive) { removeCard = true }
                    }
                } header: {
                    Text("一卡通")
                } footer: {
                    Text("通过 iCloud 钥匙串同步已保存的密码和令牌。同步手动添加的电表还需开启 iCloud 同步。用电记录与提醒由单独的开关控制。关闭后保留本机和云端记录。")
                }
                .confirmationDialog("删除此学号在 iCloud 钥匙串中的一卡通密码和令牌？", isPresented: $removeCard, titleVisibility: .visible) {
                    Button("删除", role: .destructive) {
                        do {
                            try CampusCardSync(studentID: studentID).deleteSyncedLogin()
                            hasCloudCard = false
                        } catch { cardError = String(localized: "无法更改一卡通钥匙串同步，请稍后重试。") }
                    }
                }
            }
            Section {
                Toggle("通行密钥", isOn: Binding(
                    get: { passkeySyncEnabled },
                    set: { value in
                        guard let studentID else { return }
                        do {
                            try SchoolPasskey.setSynchronization(value, studentID: studentID)
                            passkeySyncEnabled = value
                        } catch {
                            passkeySyncFailed = true
                        }
                    }
                ))
                .disabled(studentID == nil)
                #if os(iOS)
                if watch.isPaired, let studentID, !studentID.isEmpty {
                    WatchPasskeyToggle(studentID: studentID, syncEnabled: passkeySyncEnabled)
                        .id(studentID)
                }
                #endif
                Toggle("安全令牌（OTP）", isOn: Binding(
                    get: { otpSyncEnabled },
                    set: { value in
                        guard let studentID, !studentID.isEmpty else { return }
                        do {
                            try CampusOTPSecretStore.setSynchronization(value, for: studentID)
                            otpSyncEnabled = value
                        } catch {
                            otpSyncFailed = true
                        }
                    }
                ))
                .disabled(studentID?.isEmpty != false)
            } header: {
                Text("iCloud 钥匙串")
            } footer: {
                Text("通行密钥和安全令牌由各自开关单独控制，不受 iCloud 同步开关影响。关闭通行密钥同步后，当前账号的密钥仅在本机保存，仍可静默登录；同步记录会被移除，其他设备可能需要重新登记。旧版本登记的本机密钥需重新登记后才能同步。")
            }
            if let studentID {
                Section {
                    Toggle("同步学习平台登录状态和账密", isOn: Binding(
                        get: { learningEnabled },
                        set: { updateLearningSync($0, studentID: studentID) }
                    ))
                    if learningEnabled && !renewalEnabled {
                        Button("将自动登录授权和已保存的续登密码加入同步") {
                            updateLearningSync(true, studentID: studentID)
                        }
                    }
                    if !learningEnabled {
                        Button("删除已同步的学习平台凭据", role: .destructive) { removeLearning = true }
                    }
                } header: {
                    Text("学习任务")
                } footer: {
                    Text("在每台设备上为同一学号开启。iCloud 钥匙串同步五个平台的会话、超星和智慧树的自动登录授权、超星使用的校园密码，以及 WE Learn、希冀和 PTA 已保存的续登账密。Apple 登录仅同步会话。退出平台会同步撤销该平台的授权和续登账密，保留校园密码。关闭同步保留本机和云端记录。")
                }
                .confirmationDialog("删除当前学号在 iCloud 钥匙串中的所有学习平台会话、自动登录授权和已保存的账密？", isPresented: $removeLearning, titleVisibility: .visible) {
                    Button("删除", role: .destructive) {
                        do { try LearningSync(studentID: studentID).removeCloudItems() }
                        catch { learningFailed = true }
                    }
                }
            }
        }
        .alert("一卡通同步失败", isPresented: Binding(get: { cardError != nil }, set: { if !$0 { cardError = nil } })) {
        } message: {
            Text(cardError ?? "")
        }
        .alert("学习平台钥匙串操作失败，请重试。", isPresented: $learningFailed) {}
        .alert("无法更改安全令牌同步", isPresented: $otpSyncFailed) {}
        .alert("无法更改通行密钥同步", isPresented: $passkeySyncFailed) {
        } message: {
            Text("尚未更改同步设置，请稍后重试。")
        }
        .task(id: studentID) {
            otpSyncEnabled = studentID.map { CampusOTPSecretStore.syncEnabled(for: $0) } ?? false
            let cardSync = studentID.map { CampusCardSync(studentID: $0) }
            cardEnabled = cardSync?.enabled == true
            hasCloudCard = !cardEnabled && cardSync?.hasSyncedLogin == true
            renewalEnabled = studentID.map { LearningSync(studentID: $0).syncsRenewal } ?? false
            learningEnabled = studentID.map { LearningSync(studentID: $0).enabled } ?? false
            if let studentID { passkeySyncEnabled = SchoolPasskey.synchronizationEnabled(studentID: studentID) }
        }
        .fiveEggsSettingsForm()
        .navigationTitle("iCloud 钥匙串")
        .onAppear { AppDebug.log("screen.open iCloud 钥匙串") }
        .fiveEggsInlineTitle()
    }

    private func updateLearningSync(_ enabled: Bool, studentID: String) {
        let learning = LearningSync(studentID: studentID)
        do {
            let password = enabled ? try WUSTAccount.savedPassword(studentID: studentID, in: modelContext) : nil
            try learning.setEnabled(enabled, campusPassword: password)
            learningEnabled = learning.enabled
            renewalEnabled = learning.syncsRenewal
            if campus?.studentID == studentID { campus?.reloadLearningSync() }
        } catch { learningFailed = true }
    }
}

#if os(iOS)
private struct WatchPasskeyToggle: View {
    @AppStorage private var enabled: Bool
    let syncEnabled: Bool

    init(studentID: String, syncEnabled: Bool) {
        _enabled = AppStorage(wrappedValue: true, SchoolPasskey.watchSyncKey(studentID))
        self.syncEnabled = syncEnabled
    }

    var body: some View {
        Toggle("同步通行密钥至 Apple Watch", isOn: Binding(
            get: { syncEnabled && enabled },
            set: { value in
                enabled = value
                NotificationCenter.default.post(name: SchoolPasskey.watchPolicyChanged, object: nil)
            }
        ))
        .disabled(!syncEnabled)
        .accessibilityIdentifier("cloud.watchPasskey")
    }
}
#endif

struct MeterSyncToggle: View {
    let studentID: String?
    @Environment(CloudSync.self) private var sync: CloudSync?
    @Environment(ReviewDemoState.self) private var review: ReviewDemoState?
    @AppStorage(CloudSync.enabledKey) private var cloudEnabled = true

    private var enabled: Binding<Bool> {
        Binding {
            if let review { return review.cloudMeters }
            guard let studentID else { return false }
            return sync?.options.syncsHistory(for: studentID) == true
        } set: { value in
            if let review { review.cloudMeters = value }
            else if let studentID { sync?.options.setHistorySync(value, for: studentID) }
        }
    }

    var body: some View {
        let available = review?.cloudEnabled ?? cloudEnabled
        Toggle(isOn: enabled) {
            Text("同步用电记录与提醒设置")
            if available {
                Text("仅同步当前学号下相同电表的实测读数和提醒开关")
            } else {
                Text("请先在「隐私与数据」中开启 iCloud 同步。")
            }
        }
        .disabled(!available && !enabled.wrappedValue)
        .accessibilityIdentifier("cloud.meterHistory")
    }
}
