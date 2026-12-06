import SwiftUI
import WUSTFoundation

struct CloudSyncSettingsView: View {
    let sync: CloudSync
    var studentID: String? = nil
    @AppStorage(CloudSync.enabledKey) private var enabled = true
    @AppStorage(CampusNetworkPreference.otpICloudSyncKey) private var otpSyncEnabled = true
    @Environment(\.scenePhase) private var scenePhase
    @State private var otpSyncFailed = false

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
                Text("安全令牌通过 iCloud 钥匙串同步，由此开关单独控制。关闭安全令牌同步后，本机会改用设备钥匙串。")
            }
        }
        .alert("无法更改安全令牌同步", isPresented: $otpSyncFailed) {}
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
        case .failed: "同步失败，稍后自动重试"
        }
    }
}
