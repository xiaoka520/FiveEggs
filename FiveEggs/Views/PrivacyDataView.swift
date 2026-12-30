import SwiftUI

struct PrivacyDataView: View {
    let cache: CampusCache?
    let studentID: String?
    let campus: CampusSession?
    @Environment(CloudSync.self) private var sync: CloudSync?
    @Environment(ReviewDemoState.self) private var review: ReviewDemoState?
    @AppStorage(CloudSync.enabledKey) private var cloudEnabled = true
    @State private var bytes: Int64?
    @State private var keychainCount: Int?
    @State private var showsNavigationTitle = false
    @State private var showsPrivacyPolicy = false

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 0) {
                    SettingsIcon("hand.raised.fill", tint: .blue, size: 60)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .padding(.bottom, 16)
                    Text("隐私与数据")
                        .font(.title2.bold())
                        .accessibilityAddTraits(.isHeader)
                        .onScrollVisibilityChange(threshold: 0.5) { visible in
                            showsNavigationTitle = !visible
                        }
                    Text("五颗蛋直接与学校及相关服务通信。你的任何数据都不会经过开发者服务器。跨设备同步由你的私人 iCloud 提供。")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                    Button {
                        showsPrivacyPolicy = true
                    } label: {
                        Text("了解更多…")
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .tint(.blue)
                    .accessibilityIdentifier("privacy.learnMore")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }

            if review != nil || cache != nil {
                Section("本机存储") {
                    NavigationLink {
                        if let review { ReviewCacheSettingsView(review: review) }
                        else if let cache { CacheSettingsView(cache: cache, sync: sync ?? CloudSync()) }
                    } label: {
                        LabeledContent {
                            if let review {
                                Text(review.cacheDate == nil ? "暂无缓存" : "演示数据")
                            } else if let bytes, bytes > 0 {
                                Text(bytes, format: .byteCount(style: .file))
                            } else if bytes == 0 {
                                Text("暂无缓存")
                            } else {
                                Text("—")
                            }
                        } label: {
                            IconLabel("缓存设置", symbol: "archivebox.fill", tint: .gray)
                        }
                    }
                    .accessibilityIdentifier("privacy.cache")
                }
            }

            if review != nil || sync != nil {
                Section {
                    NavigationLink {
                        if let review { ReviewCloudSettingsView(review: review) }
                        else if let sync { CloudSyncSettingsView(sync: sync, studentID: studentID) }
                    } label: {
                        LabeledContent {
                            Text((review?.cloudEnabled ?? cloudEnabled) ? "已开启" : "已关闭")
                        } label: {
                            IconLabel("iCloud 同步", symbol: "icloud.fill", tint: .blue)
                        }
                    }
                    .accessibilityIdentifier("privacy.cloud")
                    if studentID != nil || review != nil {
                        NavigationLink {
                            if let review { ReviewKeychainSettingsView(review: review) }
                            else if let sync {
                                KeychainSettingsView(sync: sync, studentID: studentID, campus: campus)
                            }
                        } label: {
                            LabeledContent {
                                if let count = enabledCount { Text("\(count) 项开启") }
                            } label: {
                                IconLabel("iCloud 钥匙串", symbol: "key.fill", tint: .green)
                            }
                        }
                        .accessibilityIdentifier("privacy.keychain")
                        NavigationLink {
                            MeterPrivacyView(studentID: studentID, campus: campus)
                        } label: {
                            LabeledContent {
                                Text(historyStatus)
                            } label: {
                                IconLabel("宿舍用电记录与提醒", symbol: "bolt.fill", tint: .orange)
                            }
                        }
                        .accessibilityIdentifier("privacy.meter")
                    }
                } header: {
                    Text("跨设备同步")
                } footer: {
                    Text("关闭 iCloud 同步后，钥匙串仍可独立同步。")
                }
            }

            Section("隐私说明") {
                NavigationLink {
                    SignOutPrivacyView()
                } label: {
                    IconLabel("退出后保留什么", symbol: "rectangle.portrait.and.arrow.right", tint: .purple)
                }
                NavigationLink {
                    PrivacyPolicyView()
                } label: {
                    IconLabel("隐私政策", symbol: "doc.text.fill", tint: .blue)
                }
            }
        }
        .modifier(AccessibleDetailLayout())
        .fiveEggsSettingsForm()
        .navigationTitle(showsNavigationTitle ? "隐私与数据" : "")
        .navigationDestination(isPresented: $showsPrivacyPolicy) { PrivacyPolicyView() }
        .task(id: studentID) {
            guard review == nil else { return }
            if let studentID, let passkey = SchoolPasskey.synchronizationPreference(studentID: studentID) {
                keychainCount = [passkey, CampusOTPSecretStore.syncEnabled(for: studentID),
                                 CampusCardSync(studentID: studentID).enabled,
                                 LearningSync(studentID: studentID).enabled].filter { $0 }.count
            } else {
                keychainCount = nil
            }
            let size = await cache?.fileSize()
            if !Task.isCancelled { bytes = size }
        }
    }

    private var historyStatus: LocalizedStringKey {
        let enabled = review?.cloudMeters ?? (studentID.map { sync?.options.syncsHistory(for: $0) == true } ?? false)
        guard enabled else { return "同步已关闭" }
        return (review?.cloudEnabled ?? cloudEnabled) ? "同步已开启" : "同步已暂停"
    }

    private var enabledCount: Int? {
        guard let review else { return keychainCount }
        return [review.cloudPasskey, review.cloudOTP, review.cloudLearning].filter { $0 }.count
    }
}

private struct MeterPrivacyView: View {
    let studentID: String?
    let campus: CampusSession?
    @Environment(ReviewDemoState.self) private var review: ReviewDemoState?

    var body: some View {
        Form {
            Section {
                MeterSyncToggle(studentID: studentID)
            } footer: {
                Text("请在每台设备上分别开启同步。通知权限和发送时间由各设备单独管理。")
            }
            if review == nil, let studentID, let campus {
                MeterReminderSettings(studentID: studentID, session: campus.campusCard)
                    .id(studentID)
            }
            Section("记录保留规则") {
                Text("按北京时间，每块电表每天保留最后一次读数。写入或合并时保留当天和前 29 天的记录。")
                Text("估算余额只保存在本机。关闭同步或退出账号不会删除 iCloud 中已有的记录。")
            }
            Section {
                NavigationLink("退出后保留什么") { SignOutPrivacyView() }
            }
        }
        .fiveEggsSettingsForm()
        .navigationTitle("宿舍用电记录与提醒")
        .fiveEggsInlineTitle()
    }
}

private struct SignOutPrivacyView: View {
    var body: some View {
        Form {
            Section("宿舍用电记录与提醒") {
                detail("只退出校园账号或一卡通", "本机保留用电记录和提醒设置，暂停电量提醒。")
                detail("先退出一卡通，再退出校园账号", "如果期间没有重新登录一卡通，本机会清除该账号的用电记录和提醒设置。")
                detail("切换校园账号", "成功切换后，原账号的本机用电记录和提醒设置会被清除。")
            }
            Section("其他数据") {
                detail("iCloud 和学校系统", "退出校园账号不会自动清空 iCloud，也不会删除学校系统保存的信息。")
            }
        }
        .fiveEggsSettingsForm()
        .navigationTitle("退出后保留什么")
        .fiveEggsInlineTitle()
    }

    private func detail(_ title: LocalizedStringKey, _ message: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(message).font(.subheadline).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
