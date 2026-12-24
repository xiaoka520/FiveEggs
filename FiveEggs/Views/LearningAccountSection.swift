import SwiftUI
import WUSTFoundation

struct LearningAccountSection: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let campus: CampusSession?
    let review: ReviewDemoState?
    @State private var logout: CampusTool?
    @Binding var login: CampusTool?
    @Binding var showConsent: Bool

    var body: some View {
        Section {
            row(.chaoxing, "超星", "checkmark.circle.fill", .purple)
            row(.zhihuishu, "智慧树", "tree.fill", .mint)
            row(.weLearn, "WE Learn", "book.pages.fill", .blue)
            row(.educg, "希冀", "chevron.left.forwardslash.chevron.right", .orange)
            row(.pta, "PTA", "terminal", .indigo)
        } header: {
            Text("学习平台")
        } footer: {
            if review != nil {
                Text("仅展示已登录的示例平台。演示不会连接真实账号。")
            } else {
                Text("登录后，平台任务会显示在「工具」。超星使用当前校园账号登录。")
            }
        }
        .onAppear {
            if review == nil {
                campus?.pta.resumeLogin()
                campus?.educg.resumeLogin()
            }
        }
    }

    private func signedIn(_ tool: CampusTool) -> Bool {
        if let review { return !review.disconnectedPlatforms.contains(tool) }
        return campus?.isLearningSignedIn(tool) == true
    }

    private func busy(_ tool: CampusTool) -> Bool {
        guard let campus, review == nil else { return false }
        switch tool {
        case .chaoxing: return campus.chaoxingBusy
        case .zhihuishu: return !signedIn(tool) && campus.zhihuishu.loading
        case .pta: return campus.pta.loading && !signedIn(tool)
        case .educg: return campus.educg.loading && !signedIn(tool)
        case .weLearn: return !signedIn(tool) && campus.weLearn.loading
        default: return false
        }
    }

    private func row(_ tool: CampusTool, _ title: LocalizedStringKey, _ symbol: String, _ tint: Color) -> some View {
        let connected = signedIn(tool)
        return VStack(alignment: .leading, spacing: 8) {
            if typeSize.isAccessibilitySize {
                Label { Text(title) } icon: { Image(systemName: symbol).font(.system(size: 24)).foregroundStyle(tint) }
            }
            HStack {
                if !typeSize.isAccessibilitySize {
                    Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(tint) }
                    Spacer()
                }
                if busy(tool) {
                    ProgressView().controlSize(.small).accessibilityLabel("正在登录")
                } else {
                    if connected { Text("已登录").font(.subheadline).foregroundStyle(.secondary) }
                    if typeSize.isAccessibilitySize && connected { Spacer() }
                    Button {
                        if connected { logout = tool }
                        else { signIn(tool) }
                    } label: {
                        Text(connected ? "退出" : "登录")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("learning." + tool.rawValue)
                    .confirmationDialog("退出平台账号？", isPresented: Binding(
                        get: { logout == tool }, set: { if !$0 { logout = nil } }
                    ), titleVisibility: .visible) {
                        Button("退出登录", role: .destructive) { signOut(tool) }
                        Button("取消", role: .cancel) {}
                    } message: {
                        if review != nil { Text("退出后，工具页将隐藏该示例平台。") }
                        else { Text("将清除该平台的会话、自动登录授权、续登密码和本机任务缓存。已加入同步的项目也会从 iCloud 钥匙串移除。校园账号和校园密码不受影响。") }
                    }
                }
            }
            if let campus, review == nil {
                if tool == .chaoxing, let failure = campus.chaoxingFailure {
                    Text(failure).font(.footnote).foregroundStyle(.secondary)
                } else if tool == .zhihuishu, !connected, let failure = campus.zhihuishu.loginFailure {
                    Text(failure).font(.footnote).foregroundStyle(.secondary)
                } else if tool == .weLearn, !connected, let failure = campus.weLearn.loginFailure {
                    Text(failure).font(.footnote).foregroundStyle(.secondary)
                } else if tool == .pta, let failure = campus.pta.failure {
                    Text(failure).font(.footnote).foregroundStyle(.secondary)
                    if !connected {
                        Button("退出登录", role: .destructive) { logout = .pta }
                            .buttonStyle(.borderless).font(.footnote)
                    }
                } else if tool == .educg {
                    if campus.educg.expired {
                        Text(campus.educg.failure ?? String(localized: "希冀登录已失效，请重新登录。"))
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("退出登录", role: .destructive) { logout = .educg }
                            .buttonStyle(.borderless).font(.footnote)
                    } else if !connected, let failure = campus.educg.failure {
                        Text("希冀自动登录失败。\(failure)").font(.footnote).foregroundStyle(.secondary)
                    }
                    if campus.educg.storageFailure {
                        Text("希冀会话或缓存读写失败，请重试。").font(.footnote).foregroundStyle(.secondary)
                    }
                } else if tool == .weLearn && campus.weLearn.expired {
                    Text("WE Learn 登录已失效，请重新登录。").font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func signIn(_ tool: CampusTool) {
        if let review { review.disconnectedPlatforms.remove(tool); return }
        guard let campus else { return }
        switch tool {
        case .chaoxing: campus.connectChaoxing(manual: true)
        case .zhihuishu:
            if campus.zhihuishu.allowsAutomaticLogin { campus.zhihuishu.connect() }
            else { showConsent = true }
        case .weLearn:
            campus.weLearn.loginRetry.cancel()
            login = tool
        case .educg, .pta: login = tool
        default: break
        }
    }

    private func signOut(_ tool: CampusTool) {
        if let review { review.disconnectedPlatforms.insert(tool); return }
        switch tool {
        case .chaoxing: campus?.disconnectChaoxing()
        case .zhihuishu:
            campus?.zhihuishu.signOut()
        case .pta: campus?.pta.signOut()
        case .educg: campus?.educg.signOut()
        case .weLearn: campus?.weLearn.signOut()
        default: break
        }
    }
}
