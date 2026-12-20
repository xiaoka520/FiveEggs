import SwiftUI
import WUSTFoundation

struct LearningAccountSection: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let campus: CampusSession?
    let review: ReviewDemoState?
    @State private var logout: CampusTool?
    @Binding var login: CampusTool?
    @Binding var showConsent: Bool
    @Binding var automaticLogin: Bool
    @Binding var loginFailed: Bool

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
        case .zhihuishu: return automaticLogin || (!signedIn(tool) && campus.zhihuishu.loading)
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
                        else if tool == .pta { Text("将删除本机 PTA 密码、会话和任务缓存。开启 PTA 同步时也会移除同步会话。") }
                        else if tool == .educg { Text("将删除本机保存的希冀密码、会话和任务缓存。若希冀已加入同步，也会移除同步的会话。") }
                        else if tool == .chaoxing { Text("清除本机超星任务缓存并停止自动登录，不会退出校园账号。") }
                        else if tool == .zhihuishu { Text("将撤销自动登录授权并清除任务缓存。开启同步时，也会移除同步的智慧树会话和独立密码。") }
                        else { Text("将清除本机任务缓存。开启同步时，也会移除同步的 WE Learn 会话和账密。") }
                    }
                }
            }
            if let campus, review == nil {
                if tool == .chaoxing, let failure = campus.chaoxingFailure {
                    Text(failure).font(.footnote).foregroundStyle(.secondary)
                } else if tool == .zhihuishu && loginFailed && !connected {
                    Text("自动登录失败。再次点「登录」可手动验证。").font(.footnote).foregroundStyle(.secondary)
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
            campus.zhihuishu.loginRetry.cancel()
            if !loginFailed, (try? campus.hasSavedTeachingPassword()) == true {
                if campus.zhihuishu.allowsAutomaticLogin {
                    campus.zhihuishu.grantAutomaticLogin()
                    automaticLogin = true
                } else { showConsent = true }
            } else { login = tool }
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
            loginFailed = false
            campus?.zhihuishu.signOut()
        case .pta: campus?.pta.signOut()
        case .educg: campus?.educg.signOut()
        case .weLearn: campus?.weLearn.signOut()
        default: break
        }
    }
}
