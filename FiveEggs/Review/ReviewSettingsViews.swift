import SwiftUI

struct ReviewNetworkSettingsView: View {
    @AppStorage(CampusNetworkPreference.allowsIPv6Key) private var allowsIPv6 = false
    var body: some View {
        Form {
            Section {
                Toggle("允许 IPv6", isOn: $allowsIPv6)
            } footer: {
                Text("演示开关不会创建网络连接或改变真实账号的网络配置。")
            }
        }
        .fiveEggsSettingsForm()
        .navigationTitle("网络设置")
    }
}

struct ReviewCloudSettingsView: View {
    @Bindable var review: ReviewDemoState
    var body: some View {
        Form {
            Section {
                Toggle("打开 iCloud 同步", isOn: $review.cloudEnabled)
                if review.cloudEnabled {
                    LabeledContent("同步状态", value: review.cloudSynced ? "演示同步完成" : "尚未演示同步")
                    Button("立即同步") { review.cloudSynced = true }
                }
            } footer: { Text("此处模拟同步状态，不访问 CloudKit 或 iCloud 钥匙串。") }
            if review.cloudEnabled {
                Section("同步内容") {
                    Toggle("课表", isOn: $review.cloudTimetable)
                    Toggle("设置", isOn: $review.cloudPreferences)
                    Toggle("缓存内容", isOn: $review.cloudCaches)
                    Toggle("安全令牌（OTP）", isOn: $review.cloudOTP)
                    #if os(iOS)
                    Toggle("物联网设备账户", isOn: $review.cloudLaundry)
                    #endif
                }
            }
        }
        .fiveEggsSettingsForm()
        .navigationTitle("iCloud 同步")
    }
}

struct ReviewCacheSettingsView: View {
    @Bindable var review: ReviewDemoState
    var body: some View {
        Form {
            Section {
                LabeledContent("最近缓存时间") {
                    if let date = review.cacheDate { Text(date, format: .dateTime.hour().minute().second()) }
                    else { Text("暂无缓存") }
                }
                TwoTapConfirmationButton("清理缓存", confirmation: "再次点击清理缓存", role: .destructive) {
                    review.cacheDate = nil
                }
                Button("重新加载演示数据") { review.cacheDate = .now }
            } footer: {
                Text("此处仅演示缓存操作，示例数据始终可用，不读取或删除真实账号缓存。")
            }
        }
        .fiveEggsSettingsForm()
        .navigationTitle("缓存设置")
    }
}

struct ReviewVerificationLauncher: View {
    let review: ReviewDemoState
    @State private var showingVerification = false
    @State private var verified = false
    var body: some View {
        Form {
            Section {
                Label(verified ? "演示验证已通过" : "体验邮箱、短信和安全令牌验证",
                      systemImage: verified ? "checkmark.shield" : "shield")
                Button("开始二次验证") { showingVerification = true }
            } footer: { Text("邮箱在左，短信在右；默认方式跟随演示设置。获取后输入 123456，输入其他内容可体验错误提示。") }
        }
        .fiveEggsSettingsForm()
        .navigationTitle("二次验证体验")
        .sheet(isPresented: $showingVerification) {
            ReviewSecurityVerificationView(review: review, purpose: "登录二次验证") { verified = true }
        }
    }
}

/// Reads the review suite from the environment, below ReviewDemoView's defaultAppStorage.
struct ReviewAppearance<Content: View>: View {
    @AppStorage(AppPalette.storageKey) private var palette: AppPalette = .single
    @ViewBuilder let content: () -> Content
    var body: some View { content().fiveEggsPalette(palette) }
}

struct ReviewGuideView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("数据与设备") {
                    Text("课表及教务、图书馆页面使用虚构示例数据，可切换筛选条件和查看详情。校园身份二维码仅作界面演示，不能用于通行。")
                    Text("工具 → 饮水洗衣：选择示例洗衣机、饮水机或淋浴设备，体验模拟启动和结算，不会付款或操作真实设备。")
                }
                Section("账号与验证") {
                    Text("我 → 设置 → 学校通行密钥：登记、验证和移除仅改变演示状态。短信或邮箱需先点击获取，演示验证码统一为 123456，其他值会显示错误。")
                    Text("登记演示密钥后，可手动开启生物识别，验证成功后进入「体验通行密钥登录」。此验证使用设备真实的 Face ID 或 Touch ID；未配置生物识别时会提示不可用。")
                    Text("安全令牌（OTP）支持演示配置、验证和删除，不保存真实种子。")
                }
                Section("设置与退出") {
                    Text("外观、默认验证码方式、静默登录、网络、同步和缓存设置均可体验。同步状态为模拟结果，不上传任何数据。小组件和实时活动可显示演示数据。")
                    Text("顶部「退出演示」返回登录页，清除本次演示设置。正常校园服务仍需自己的学校账号。")
                }
            }
            .navigationTitle("演示说明")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 500, minHeight: 450)
        #endif
    }
}
