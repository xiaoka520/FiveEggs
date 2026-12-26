import SwiftUI
import WUSTFoundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct PasskeyRegistrationPrompt: Identifiable {
    let challenge: PasskeyRegistrationChallenge
    var id: UUID { challenge.id }
}

/// UI data shared by real school verification and the isolated review simulator.
struct VerificationChallengePresentation {
    let methods: [PasskeyRegistrationVerificationMethod]
    let maskedPhone: String?
    let maskedEmail: String?
    let automaticOTPRejected: Bool

    init(_ challenge: PasskeyRegistrationChallenge) {
        methods = challenge.methods
        maskedPhone = challenge.maskedPhone
        maskedEmail = challenge.maskedEmail
        automaticOTPRejected = challenge.automaticOTPRejected
    }

    init(methods: [PasskeyRegistrationVerificationMethod], maskedPhone: String?, maskedEmail: String?) {
        self.methods = methods
        self.maskedPhone = maskedPhone
        self.maskedEmail = maskedEmail
        automaticOTPRejected = false
    }
}

/// Continues the same WF registration challenge; sending a code never submits registration.
struct PasskeyRegistrationVerificationView: View {
    let challenge: VerificationChallengePresentation
    let savedPassword: String?
    let removing: Bool
    let sendCode: (PasskeyRegistrationVerificationMethod) async throws -> Int?
    let demoPurpose: String?
    let loadPasswordCaptcha: () async throws -> Data
    let submit: (PasskeyRegistrationVerificationMethod, String, String?) async throws -> Void
    let onCancel: () -> Void

    @State private var method: PasskeyRegistrationVerificationMethod
    @State private var input = ""
    @State private var captchaCode = ""
    @State private var captcha: Data?
    @State private var loadingCaptcha = false
    @State private var busy = false
    @State private var issue: String?
    @State private var sent: Set<PasskeyRegistrationVerificationMethod> = []
    @State private var deadlines: [PasskeyRegistrationVerificationMethod: Date] = [:]
    @State private var now = Date()
    @State private var operation: Task<Void, Never>?

    init(challenge: PasskeyRegistrationChallenge, savedPassword: String?, removing: Bool = false,
         sendCode: @escaping (PasskeyRegistrationVerificationMethod) async throws -> PasskeyRegistrationCodeReceipt,
         loadPasswordCaptcha: @escaping () async throws -> Data,
         submit: @escaping (PasskeyRegistrationVerificationMethod, String, String?) async throws -> Void,
         onCancel: @escaping () -> Void) {
        self.init(presentation: VerificationChallengePresentation(challenge), savedPassword: savedPassword,
                  removing: removing, sendCode: { try await sendCode($0).resendAfterSeconds },
                  loadPasswordCaptcha: loadPasswordCaptcha, submit: submit, onCancel: onCancel)
    }

    init(presentation: VerificationChallengePresentation, savedPassword: String? = nil, removing: Bool = false,
         preference: VerificationPreference = .current, demoPurpose: String? = nil,
         sendCode: @escaping (PasskeyRegistrationVerificationMethod) async throws -> Int?,
         loadPasswordCaptcha: @escaping () async throws -> Data = { Data() },
         submit: @escaping (PasskeyRegistrationVerificationMethod, String, String?) async throws -> Void,
         onCancel: @escaping () -> Void) {
        self.challenge = presentation
        self.demoPurpose = demoPurpose
        self.savedPassword = savedPassword
        self.removing = removing
        self.sendCode = sendCode
        self.loadPasswordCaptcha = loadPasswordCaptcha
        self.submit = submit
        self.onCancel = onCancel
        let delivery: [PasskeyRegistrationVerificationMethod] = preference == .email
            ? [.email, .phone] : [.phone, .email]
        let preferred = delivery + [.otp, .password]
        let initialMethod = preferred.first(where: presentation.methods.contains) ?? .otp
        _method = State(initialValue: initialMethod)
        _input = State(initialValue: initialMethod == .password ? savedPassword ?? "" : "")
    }

    private var usesCodeDelivery: Bool { method == .phone || method == .email }
    private var remaining: Int { max(0, Int(ceil((deadlines[method] ?? .distantPast).timeIntervalSince(now)))) }
    private var canSubmit: Bool {
        !busy && !input.isEmpty && challenge.methods.contains(method) &&
            (method != .password || (!captchaCode.isEmpty && captcha != nil && !loadingCaptcha)) &&
            (!usesCodeDelivery || sent.contains(method))
    }

    var body: some View {
        ContentSizedSheet {
            ScrollView {
                verificationContent
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(AppPaletteBackground())
            .navigationTitle(demoPurpose == nil ? (removing ? "移除身份验证" : "登记身份验证") : "演示二次验证")
            .fiveEggsSheetTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", action: onCancel).disabled(busy) }
            }
        }
        #if os(macOS)
        .frame(minWidth: 500, idealWidth: 620, minHeight: 360)
        #endif
        .interactiveDismissDisabled(busy)
        .onChange(of: method) { _, _ in
            input = method == .password ? savedPassword ?? "" : ""
            captchaCode = ""
            captcha = nil
            issue = nil
        }
        .onDisappear { operation?.cancel(); input = ""; captchaCode = ""; captcha = nil }
        .task(id: method) { if method == .password { await refreshCaptcha() } }
        .task {
            while !Task.isCancelled {
                now = .now
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
            }
        }
    }

    // Shared with the offline layout preview; has no automatic network actions.
    var verificationContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "checkmark.shield")
                    .font(.title2).foregroundStyle(.tint).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(demoPurpose.map { String(localized: "验证身份：\($0)") } ?? (removing ? String(localized: "验证身份以移除密钥") : String(localized: "验证身份以继续登记"))).font(.headline)
                    Text(demoPurpose == nil ? (removing ? "选择验证方式，完成后 App 会撤销当前学校密钥。" : "选择验证方式，完成后 App 会继续登记密钥。") : "选择验证方式，完成后继续本次演示操作。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let demoPurpose {
                Label("演示：\(demoPurpose)。点击获取后使用 123456 验证，不会发送短信或邮件。", systemImage: "info.circle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if challenge.automaticOTPRejected {
                Label("本机令牌未通过，可输入当前动态口令或切换其他方式。", systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if challenge.methods.isEmpty {
                Text("学校暂未提供可用的验证方式，请稍后重试。")
            } else {
                VerificationMethodSelector(options: [PasskeyRegistrationVerificationMethod.email, .phone, .otp, .password].filter(challenge.methods.contains).map {
                    VerificationMethodOption(value: $0, title: $0.title, symbol: $0.symbol)
                }, selection: $method)
                .disabled(busy)
                verificationPanel
            }
            if let issue {
                Label(issue, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .frame(maxWidth: 680)
        .frame(maxWidth: .infinity)
    }

    private var verificationPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label(destination, systemImage: method.symbol)
                    .font(.subheadline).privacySensitive()
                Spacer()
                if usesCodeDelivery {
                    Text(sent.contains(method) ? "已发送" : "未发送")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if method == .password {
                SecureField("学校统一认证密码", text: $input)
                    .textContentType(.password).privacySensitive()
                    .textFieldStyle(.roundedBorder).disabled(busy)
                HStack(spacing: 12) {
                    TextField("图片验证码", text: $captchaCode)
                        .textFieldStyle(.roundedBorder)
                        .fiveEggsNoCapitalization().autocorrectionDisabled().disabled(busy)
                    captchaImage
                    Button("换一张") { operation = Task { await refreshCaptcha() } }
                        .disabled(busy || loadingCaptcha)
                }
            } else {
                VerificationCodeEntry(title: "验证码", code: $input) {
                    if usesCodeDelivery {
                        Button(remaining > 0 ? "\(remaining)s" : "获取验证码") { send() }
                            .buttonStyle(.bordered).controlSize(.large)
                            .disabled(busy || remaining > 0)
                    }
                }
                .disabled(busy)
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Text(method == .password ? "输入密码和图片验证码" :
                    (usesCodeDelivery ? "点击获取后才会发送验证码" : "使用验证器当前显示的动态口令"))
                    .font(.footnote).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("验证并继续") { verify() }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(!canSubmit)
            }
        }
        .padding(18)
        .background(Color.fiveEggsSecondarySystemGroupedBackground, in: RoundedRectangle(cornerRadius: 22))
    }

    private var destination: String {
        switch method {
        case .phone: challenge.maskedPhone ?? String(localized: "学校预留手机号")
        case .email: challenge.maskedEmail ?? String(localized: "学校预留邮箱")
        case .otp: "安全令牌"
        case .password: "学校统一认证密码"
        }
    }

    @ViewBuilder private var captchaImage: some View {
        if let captcha {
            #if os(macOS)
            if let image = NSImage(data: captcha) {
                Image(nsImage: image).resizable().scaledToFit().frame(width: 120, height: 48)
                    .accessibilityLabel("学校图片验证码")
            }
            #else
            if let image = UIImage(data: captcha) {
                Image(uiImage: image).resizable().scaledToFit().frame(width: 120, height: 48)
                    .accessibilityLabel("学校图片验证码")
            }
            #endif
        } else if loadingCaptcha { ProgressView() }
    }

    private func refreshCaptcha() async {
        loadingCaptcha = true
        captcha = nil
        captchaCode = ""
        defer { loadingCaptcha = false }
        do {
            let data = try await loadPasswordCaptcha()
            try Task.checkCancellation()
            captcha = data
        } catch is CancellationError {}
        catch { issue = campusErrorMessage(error) }
    }

    private func send() {
        guard !busy, remaining == 0 else { return }
        let requestedMethod = method
        busy = true
        issue = nil
        operation = Task {
            defer { busy = false }
            do {
                let receipt = try await sendCode(requestedMethod)
                try Task.checkCancellation()
                sent.insert(requestedMethod)
                now = .now
                deadlines[requestedMethod] = now.addingTimeInterval(TimeInterval(max(1, receipt ?? 60)))
            } catch is CancellationError {}
            catch { issue = campusErrorMessage(error) }
        }
    }

    private func verify() {
        guard canSubmit else { return }
        let value = method == .password ? input : input.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedMethod = method
        let password = method == .password ? input : nil
        let verificationCode = method == .password ? captchaCode : value
        busy = true
        issue = nil
        operation = Task {
            defer { busy = false; input = "" }
            do { try await submit(requestedMethod, verificationCode, password) }
            catch is CancellationError {}
            catch {
                issue = campusErrorMessage(error)
                if requestedMethod == .password { await refreshCaptcha() }
            }
        }
    }
}

private extension PasskeyRegistrationVerificationMethod {
    var symbol: String {
        switch self {
        case .phone: "message"
        case .email: "envelope"
        case .otp: "key.horizontal"
        case .password: "lock"
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .phone: "短信验证码"
        case .email: "邮箱验证码"
        case .otp: "安全令牌"
        case .password: "学校密码"
        }
    }
}
