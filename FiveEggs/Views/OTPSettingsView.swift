import SwiftUI
import WUSTFoundation

struct OTPSettingsView: View {
    let studentID: String
    let campus: CampusSession?
    @State private var configured: Bool?
    @State private var setup: SecondaryVerificationModel?
    @State private var needsPassword = false
    @State private var password = ""
    @State private var isConfiguring = false
    @State private var issue: LocalizedStringKey?

    var body: some View {
        Group {
            if configured == true {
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
            if configured == false {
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
            let found = try await CampusOTPSecretStore.isConfigured(for: studentID)
            try Task.checkCancellation()
            configured = found
            if found { needsPassword = false }
            issue = nil
        } catch is CancellationError {
            return
        } catch {
            configured = nil
            issue = "暂时无法读取安全令牌，请重试。"
        }
    }

    private func configure() async {
        defer { password = ""; isConfiguring = false; setup = nil }
        issue = nil
        do {
            guard let campus else { throw WUSTLoginClientError.notAuthenticated }
            _ = try await campus.securitySession(for: studentID, password: needsPassword ? password : nil,
                                                 bindingToken: true) { setup = $0 }
            try Task.checkCancellation()
            await loadStatus()
            if configured == false {
                issue = "学校此次未要求二次验证，暂时无法配置令牌。"
            }
        } catch is CancellationError {
            return
        } catch AuthServerReAuthError.methodUnavailable(.otp) {
            issue = "学校未向该账号开放安全令牌验证方式。"
        } catch WUSTLoginClientError.notAuthenticated, AuthServerCredentialError.invalidCredentials,
                PersonalCenterError.authenticationRequired {
            needsPassword = true
            if !password.isEmpty { issue = "账号或密码错误，请检查后重试。" }
        } catch {
            if !Task.isCancelled { issue = "学校认证未完成，请稍后重试。" }
        }
    }

    private func deleteToken() async throws {
        guard let campus, campus.studentID == studentID else { throw WUSTLoginClientError.studentIDMismatch }
        try await CampusOTPSecretStore.deleteConfirmedToken(for: studentID)
        await loadStatus()
    }
}
