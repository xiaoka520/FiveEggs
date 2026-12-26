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
        Group {
            if case .configured = status {
                OTPViewer(source: .school(studentID), delete: deleteToken)
            } else {
                setupForm
            }
        }
        .navigationTitle("安全令牌")
        .onAppear { AppDebug.log("screen.open 安全令牌") }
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

    private var setupForm: some View {
        EggTokenPanel(open: false) {
            if case .notConfigured = status {
                Text("本机没有该账号的安全令牌")
                    .font(.headline).multilineTextAlignment(.center)
                Text("短信登录用户也可以在这里配置。令牌通过学校验证后保存到本机钥匙串。")
                    .font(.subheadline).foregroundStyle(.secondary)
                if needsPassword {
                    SecureField("学校统一认证密码", text: $password)
                        .textContentType(.password)
                        .textFieldStyle(.roundedBorder)
                        .privacySensitive()
                }
                Button { isConfiguring = true } label: {
                    if isConfiguring {
                        ProgressView("正在连接学校统一认证").tint(.white)
                    } else {
                        Text("配置安全令牌")
                    }
                }
                .buttonStyle(TokenButtonStyle())
                .disabled(isConfiguring || (needsPassword && password.isEmpty))
            } else if issue == nil {
                ProgressView()
            } else {
                Button("重试") { Task { await loadStatus() } }
                    .buttonStyle(TokenButtonStyle())
            }

            if let issue {
                Text(issue).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func loadStatus() async {
        do {
            let client = try client ?? makeCampusLoginClient(username: studentID)
            self.client = client
            status = await client.otpStatus()
            if case .notConfigured = status {
                needsPassword = (try? WUSTAccount.savedPassword(studentID: studentID, in: modelContext)) == nil
            }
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

    private func deleteToken() async throws {
        guard let client else { return }
        try await client.deleteOTPSecret()
        await loadStatus()
    }
}
