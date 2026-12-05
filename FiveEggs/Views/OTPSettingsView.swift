import SwiftData
import SwiftUI
import WUSTFoundation

struct OTPSettingsView: View {
    let studentID: String

    @Environment(\.modelContext) private var modelContext
    @State private var client: WUSTLoginClient?
    @State private var status: WUSTLoginClient.OTPStatus?
    @State private var setup: SecondaryVerificationModel?
    @State private var needsPassword = false
    @State private var password = ""
    @State private var isConfiguring = false
    @State private var issue: LocalizedStringKey?

    var body: some View {
        Form {
            Section {
                if let status {
                    switch status {
                    case .configured:
                        Label("本机已保存安全令牌", systemImage: "checkmark.shield")
                        TwoTapConfirmationButton("删除本机令牌", confirmation: "再次点击确认删除", role: .destructive,
                                                 message: "仅删除本机令牌，学校绑定不受影响。") {
                            Task { await deleteToken() }
                        }
                    case .notConfigured:
                        Label("本机没有该账号的安全令牌", systemImage: "key.slash")
                        if needsPassword {
                            SecureField("学校统一认证密码", text: $password)
                                .textContentType(.password)
                                .privacySensitive()
                        }
                        Button("配置安全令牌") { isConfiguring = true }
                            .disabled(isConfiguring || (needsPassword && password.isEmpty))
                        if isConfiguring { ProgressView("正在连接学校统一认证") }
                    }
                } else if issue == nil {
                    ProgressView()
                } else {
                    Button("重试") { Task { await loadStatus() } }
                }
            } footer: {
                Text("短信登录用户也可以在这里配置。令牌通过学校验证后保存到本机钥匙串。")
            }

            if let issue {
                Section {
                    Text(issue).foregroundStyle(.secondary)
                }
            }
        }
        .fiveEggsSettingsForm()
        .navigationTitle("安全令牌（OTP）")
        .fiveEggsInlineTitle()
        .sheet(item: $setup, onDismiss: {
            Task { await loadStatus() }
        }) { model in
            SecondaryVerificationView(model: model)
        }
        .task { await loadStatus() }
        .task(id: isConfiguring) {
            if isConfiguring { await configure() }
        }
    }

    private func loadStatus() async {
        do {
            let client = try client ?? makeCampusLoginClient(username: studentID)
            self.client = client
            status = await client.otpStatus()
            needsPassword = (try? WUSTAccount.savedPassword(studentID: studentID, in: modelContext)) == nil
            issue = nil
        } catch {
            issue = "暂时无法读取安全令牌，请重试。"
        }
    }

    private func configure() async {
        defer {
            password = ""
            isConfiguring = false
        }
        issue = nil
        guard let client else { return }
        let credential = needsPassword ? password : (try? WUSTAccount.savedPassword(studentID: studentID, in: modelContext))
        guard let credential, !credential.isEmpty else {
            needsPassword = true
            return
        }
        do {
            guard (try await client.loginWithAuthServer(password: credential)).isSignedIn else {
                throw WUSTLoginClientError.notAuthenticated
            }
            try Task.checkCancellation()
            if case .configured = await client.otpStatus() {
                await loadStatus()
            } else {
                issue = "学校此次未要求二次验证，暂时无法配置令牌。"
            }
        } catch {
            if let challenge = await client.pendingReAuthChallenge {
                guard !Task.isCancelled, challenge.availableMethods.contains(.otp) else {
                    await client.cancelReAuthLogin()
                    if !Task.isCancelled { issue = "学校未向该账号开放安全令牌验证方式。" }
                    return
                }
                setup = SecondaryVerificationModel(client: client, challenge: challenge, source: .settings,
                                                  account: studentID) {
                    setup = nil
                } onCancelled: {
                    setup = nil
                }
            } else if !Task.isCancelled {
                switch error {
                case AuthServerCredentialError.invalidCredentials:
                    needsPassword = true
                    issue = "账号或密码错误，请检查后重试。"
                default:
                    issue = "学校认证未完成，请稍后重试。"
                }
            }
        }
    }

    private func deleteToken() async {
        guard let client else { return }
        do {
            try await client.deleteOTPSecret()
            await loadStatus()
        } catch {
            issue = "暂时无法删除安全令牌，请重试。"
        }
    }
}
