import LocalAuthentication
import SwiftUI
import WUSTFoundation

struct ReviewSecurityVerificationView: View {
    let review: ReviewDemoState
    let purpose: String
    var removing = false
    let onVerified: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        PasskeyRegistrationVerificationView(
            presentation: .init(methods: [.email, .phone, .otp], maskedPhone: "138****0000", maskedEmail: "demo@example.com"),
            removing: removing, preference: review.verificationPreference, demoPurpose: purpose,
            sendCode: { _ in 5 },
            submit: { _, code, _ in
                try review.validateCode(code)
                onVerified()
                dismiss()
            }, onCancel: { dismiss() })
    }
}

struct ReviewOTPSettingsView: View {
    @Bindable var review: ReviewDemoState
    @State private var verifies = false
    var body: some View {
        Form {
            Section {
                Label(review.tokenConfigured ? "已配置演示安全令牌" : "尚未配置演示安全令牌",
                      systemImage: review.tokenConfigured ? "checkmark.shield" : "key")
                if review.tokenConfigured {
                    NavigationLink("演示动态口令") {
                        OTPViewer(source: .review)
                            .navigationTitle("演示动态口令")
                            .fiveEggsInlineTitle()
                    }
                    Button("体验令牌验证") { verifies = true }
                    TwoTapConfirmationButton("删除本机令牌", confirmation: "再次点击确认删除", role: .destructive) {
                        review.tokenConfigured = false
                    }
                } else {
                    Button("配置安全令牌") { verifies = true }
                }
            } footer: {
                Text("演示令牌仅在本次演示中有效，不生成或保存真实 OTP 种子，也不改变学校绑定。")
            }
        }
        .fiveEggsSettingsForm()
        .navigationTitle("安全令牌（OTP）")
        .sheet(isPresented: $verifies) {
            ReviewSecurityVerificationView(review: review, purpose: String(localized: "配置或验证安全令牌")) {
                review.tokenConfigured = true
            }
        }
    }
}

/// The same icon and actual local biometrics as LoginView, without a school request.
struct ReviewPasskeyLoginView: View {
    @Bindable var review: ReviewDemoState
    @State private var busy = false
    @State private var result: String?
    var body: some View {
        VStack(spacing: 24) {
            Text("演示通行密钥登录").font(.title2.bold())
            Text("验证通过后展示登录结果，不向学校发送请求。")
                .font(.footnote).foregroundStyle(.secondary)
            if review.passkeyConfigured && review.biometricEnabled {
                Button {
                    busy = true
                    result = nil
                    Task { @MainActor in
                        let context = LAContext()
                        defer { context.invalidate(); busy = false }
                        do {
                            guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                                   localizedReason: String(localized: "验证身份以体验演示登录")) else { return }
                            result = String(localized: "演示登录成功")
                        } catch { result = String(localized: "验证未完成，未登录。") }
                    }
                } label: {
                    Image(systemName: LoginBiometrics.symbol).font(.system(size: 30)).frame(width: 52, height: 52)
                }
                .buttonStyle(.bordered).accessibilityLabel(LoginBiometrics.title).help(LoginBiometrics.title)
                .disabled(busy)
            } else {
                Text("先登记演示密钥，并在该页面手动开启生物识别登录。")
            }
            if busy { ProgressView() }
            if let result { Text(result).accessibilityIdentifier("review.login.result") }
        }
        .padding(24)
        .navigationTitle("登录体验")
    }
}
