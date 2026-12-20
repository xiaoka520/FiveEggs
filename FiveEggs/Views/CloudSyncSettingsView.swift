import SwiftData
import SwiftUI
import WUSTFoundation

struct CloudSyncSettingsView: View {
    let sync: CloudSync
    var studentID: String? = nil
    var pta: PTASession? = nil
    var educg: EducgSession? = nil
    @State private var includesPTA = false
    @State private var includesEducg = false
    @AppStorage(CloudSync.enabledKey) private var enabled = true
    @AppStorage(CampusNetworkPreference.otpICloudSyncKey) private var otpSyncEnabled = true
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @State private var learningEnabled = false
    @State private var learningFailed = false
    @State private var removeLearning = false
    @State private var otpSyncFailed = false
    @State private var passkeySyncEnabled = true
    @State private var passkeySyncFailed = false

    var body: some View {
        Form {
            Section {
                Toggle("打开iCloud同步", isOn: Binding(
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
                    Toggle("设置", isOn: optionBinding(\.preferences))
                    Toggle("缓存内容", isOn: optionBinding(\.caches))
                    #if os(iOS)
                    Toggle("物联网设备账户", isOn: optionBinding(\.laundryAccount))
                    #endif
                } header: {
                    Text("同步内容")
                } footer: {
                    Text("设置包含界面外观、主题配色、默认作息校区和实时活动开关。缓存内容包含成绩、学分、考试等页面最近一次拉取的结果。")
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
                Toggle("安全令牌（OTP）", isOn: Binding(
                    get: { otpSyncEnabled },
                    set: { value in
                        do {
                            if let studentID,
                               let secret = try CampusNetworkPreference.otpStore().load(account: studentID, host: WUSTLoginClient.otpHost) {
                                let target = KeychainOTPSecretStore(synchronised: value)
                                try target.save(secret, account: studentID, host: WUSTLoginClient.otpHost)
                            }
                            otpSyncEnabled = value
                        } catch {
                            otpSyncFailed = true
                        }
                    }
                ))
            } header: {
                Text("iCloud 钥匙串")
            } footer: {
                Text("通行密钥和安全令牌由各自开关单独控制，不受上方同步开关影响。关闭通行密钥同步后，当前账号的密钥仅在本机保存，仍可静默登录；同步记录会被移除，其他设备可能需要重新登记。旧版本登记的本机密钥需重新登记后才能同步。")
            }
            if let studentID {
                Section {
                    Toggle("同步学习平台登录状态和账密", isOn: Binding(
                        get: { learningEnabled },
                        set: { value in
                            do {
                                let password = value ? try WUSTAccount.savedPassword(studentID: studentID, in: modelContext) : nil
                                try LearningSync(studentID: studentID).setEnabled(value, campusPassword: password)
                                learningEnabled = value
                                includesPTA = value
                                pta?.reloadIfChanged()
                                includesEducg = value
                                educg?.reloadIfChanged()
                            } catch { learningFailed = true }
                        }
                    ))
                    if learningEnabled && !includesPTA {
                        Button("将 PTA 账号和会话加入同步") {
                            do {
                                try LearningSync(studentID: studentID).includePTA()
                                includesPTA = true
                                pta?.reloadIfChanged()
                            } catch { learningFailed = true }
                        }
                    }
                    if learningEnabled && !includesEducg {
                        Button("将希冀账号和会话加入同步") {
                            do {
                                try LearningSync(studentID: studentID).includeEducg()
                                includesEducg = true
                                educg?.reloadIfChanged()
                            } catch { learningFailed = true }
                        }
                    }
                    if !learningEnabled {
                        Button("删除已同步的学习平台凭据", role: .destructive) { removeLearning = true }
                    }
                } header: {
                    Text("学习任务")
                } footer: {
                    Text("在每台设备上为同一学号开启。同步超星、智慧树和 WE Learn 的会话与账密，包括超星使用的校园密码。Apple 登录仅同步 WE Learn 会话。开启时也会同步希冀和 PTA 的账号与会话，优先使用已有的同步会话，希冀和 PTA 密码不同步。此开关独立于 CloudKit，关闭后保留云端记录。")
                }
                .confirmationDialog("删除当前学号在 iCloud 钥匙串中的所有学习平台会话和已保存的账密？", isPresented: $removeLearning, titleVisibility: .visible) {
                    Button("删除", role: .destructive) {
                        do { try LearningSync(studentID: studentID).removeCloudItems() }
                        catch { learningFailed = true }
                    }
                }
            }
        }
        .alert("学习平台钥匙串操作失败，请重试。", isPresented: $learningFailed) {}
        .alert("无法更改安全令牌同步", isPresented: $otpSyncFailed) {}
        .alert("无法更改通行密钥同步", isPresented: $passkeySyncFailed) {
        } message: {
            Text("尚未更改同步设置，请稍后重试。")
        }
        .task(id: studentID) {
            includesPTA = studentID.map { LearningSync(studentID: $0).syncsPTA } ?? false
            includesEducg = studentID.map { LearningSync(studentID: $0).syncsEducg } ?? false
            learningEnabled = studentID.map { LearningSync(studentID: $0).enabled } ?? false
            if let studentID { passkeySyncEnabled = SchoolPasskey.synchronizationEnabled(studentID: studentID) }
        }
        .fiveEggsSettingsForm()
        .navigationTitle("iCloud 同步")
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
        case .serverRejected: "iCloud 服务器拒绝请求，稍后自动重试"
        case .laundryKeyUnavailable: "等待 iCloud 钥匙串同步物联网账户密钥"
        case .failed: "同步失败，稍后自动重试"
        }
    }
}
