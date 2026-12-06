import SwiftUI
import WUSTFoundation

struct CloudSyncSettingsView: View {
    let sync: CloudSync
    var studentID: String? = nil
    @AppStorage(CloudSync.enabledKey) private var enabled = true
    @Environment(\.scenePhase) private var scenePhase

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
                    Toggle("课表", isOn: optionBinding(\.timetable))
                    Toggle("设置", isOn: optionBinding(\.preferences))
                    Toggle("缓存内容", isOn: optionBinding(\.caches))
                    Toggle("安全令牌（OTP）", isOn: Binding(
                        get: { CampusNetworkPreference.otpICloudSync },
                        set: { value in
                            UserDefaults.standard.set(value, forKey: CampusNetworkPreference.otpICloudSyncKey)
                            // Reading through the new setting moves the saved secret to the other
                            // keychain item immediately, so the choice takes effect now.
                            if let studentID {
                                _ = try? CampusNetworkPreference.otpStore().load(account: studentID, host: WUSTLoginClient.otpHost)
                            }
                        }
                    ))
                    #if os(iOS)
                    Toggle("物联网设备账户", isOn: optionBinding(\.laundryAccount))
                    #endif
                } header: {
                    Text("同步内容")
                } footer: {
                    Text("课表包含教学日历和自定义课程；设置包含界面外观、主题配色、默认作息校区和实时活动开关；"
                         + "缓存内容是成绩、学分、考试等页面最近一次拉取的结果，换设备后无需重新加载。"
                         + "安全令牌通过 iCloud 钥匙串同步，同一 Apple 账户的设备无需重新绑定；关闭后仅保留在本机。")
                }
            }
        }
        .fiveEggsSettingsForm()
        .navigationTitle("iCloud 同步")
        .fiveEggsInlineTitle()
    }

    private func optionBinding(_ keyPath: WritableKeyPath<CloudSyncOptions, Bool>) -> Binding<Bool> {
        Binding(
            get: { sync.options[keyPath: keyPath] },
            set: { sync.options[keyPath: keyPath] = $0 }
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
