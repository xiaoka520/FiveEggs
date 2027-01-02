import SwiftUI
import WUSTFoundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@MainActor
struct PasswordRecoveryView: View {
    private typealias Method = AuthServerPasswordRecoveryMethod
    private typealias RecoveryError = AuthServerPasswordRecoveryError

    private enum Step {
        case account, verification, password, complete
    }

    private enum Captcha {
        case school(AuthServerPasswordRecovery.Captcha, Image)
        case review(String)
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dismiss) private var dismiss
    @State private var recovery: AuthServerPasswordRecovery?
    @State private var step = Step.account
    @State private var account: String
    @State private var captcha: Captcha?
    @State private var captchaAnswer = ""
    @State private var isLoadingCaptcha = false
    @State private var methods: [Method]?
    @State private var method = Method.sms
    @State private var sentCodeMethod: Method?
    @State private var resendDates: [Method: Date] = [:]
    @State private var countryCode = "+86"
    @State private var phone = ""
    @State private var email = ""
    @State private var hasSentVerificationEmail = false
    @State private var code = ""
    @State private var password = ""
    @State private var confirmation = ""
    @State private var passwordRules: [String]?
    @State private var needsOfficialRecovery = false
    @State private var errorMessage: String?
    @State private var operation: Task<Void, Never>?
    @State private var isSubmittingPassword = false

    private let isReview: Bool
    private let onReset: (String) -> Void

    init(account: String, isReview: Bool = false, onReset: @escaping (String) -> Void) {
        _account = State(initialValue: account)
        _recovery = State(initialValue: isReview ? nil : AuthServerPasswordRecovery())
        self.isReview = isReview
        if isReview {
            _phone = State(initialValue: "13800000000")
            _email = State(initialValue: "review@example.com")
        }
        self.onReset = onReset
    }

    var body: some View {
        NavigationStack {
            Form {
                if isReview {
                    Section {
                        Label("演示模式", systemImage: "info.circle")
                    } footer: {
                        Text("演示短信和企业微信验证码为 123456。演示不会发送消息或修改学校密码。")
                    }
                }
                Group {
                    switch step {
                    case .account: accountSection
                    case .verification: verificationSection
                    case .password: passwordSection
                    case .complete: EmptyView()
                    }
                }
                .disabled(operation != nil && !isLoadingCaptcha)

                if step == .complete {
                    Section {
                        Label(isReview ? "演示密码重置完成" : "密码已重置", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Button("返回登录") { onReset(account) }
                    }
                } else {
                    if let errorMessage {
                        Text(verbatim: errorMessage)
                            .foregroundStyle(.red)
                            .accessibilityAddTraits(.updatesFrequently)
                    }
                    if !isReview {
                        Section {
                            Link("打开学校找回密码页面", destination: AuthServerPasswordRecovery.website)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("忘记密码")
            .onAppear { AppDebug.log("screen.open 忘记密码") }
            .fiveEggsSheetTitle()
            .toolbar {
                if step != .complete {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { dismiss() }
                            .disabled(isSubmittingPassword)
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 520, minHeight: 440, idealHeight: 530)
        #endif
        .interactiveDismissDisabled(step == .complete || isSubmittingPassword)
        .onAppear {
            if step == .account, captcha == nil {
                run { try await refreshCaptcha() }
            }
        }
        .task(id: resendDates[.sms]) {
            guard let deadline = resendDates[.sms] else { return }
            do {
                try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            } catch {
                return
            }
            await operation?.value
            guard !Task.isCancelled, resendDates[.sms] == deadline else { return }
            resendDates[.sms] = nil
            if step == .verification, method == .sms, captcha == nil {
                run(clearsError: false) { try await refreshCaptcha() }
            }
        }
        .onDisappear { operation?.cancel() }
    }

    @ViewBuilder
    private var accountSection: some View {
        Section {
            TextField("学号 / 工号", text: $account)
                .textContentType(.username)
                .fiveEggsNoCapitalization()
                .autocorrectionDisabled()
                .disabled(isReview)
            captchaFields
                .listRowSeparator(.hidden, edges: .bottom)
        } header: {
            Text("确认学校账号")
        }
        Section {
            Button(action: identifyAccount) {
                Text("下一步")
                    .frame(maxWidth: .infinity)
            }
            .disabled(operation != nil || account.trimmedForRecovery.isEmpty || !canSubmitCaptcha)
        }
    }

    private var inputLayout: AnyLayout {
        typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
    }

    private var captchaFields: some View {
        inputLayout {
            TextField("图形验证码", text: $captchaAnswer)
                .fiveEggsNoCapitalization()
                .autocorrectionDisabled()

            Button {
                run { try await refreshCaptcha() }
            } label: {
                Group {
                    if let captcha {
                        HStack(spacing: 6) {
                            captchaLabel(captcha)
                                .frame(width: typeSize.isAccessibilitySize ? nil : 100, height: typeSize.isAccessibilitySize ? 80 : 44)
                            Image(systemName: "arrow.clockwise")
                                .font(.footnote)
                        }
                    } else if operation == nil {
                        Text("加载验证码")
                            .font(.footnote)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: typeSize.isAccessibilitySize ? nil : 120, height: typeSize.isAccessibilitySize ? nil : 44)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .disabled(operation != nil)
            .accessibilityLabel(captcha == nil ? "加载验证码" : "更换验证码")
            .accessibilityHidden(captcha == nil && operation != nil)
            .accessibilityIdentifier("passwordRecovery.captcha")
        }
        #if !os(macOS)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        #endif
    }

    @ViewBuilder
    private var verificationSection: some View {
        switch methods {
        case nil:
            Section {
                Text("找回方式")
            }
        case .some(let methods) where methods.isEmpty:
            Section {
                Text("请前往学校页面完成身份验证。")
            }
        case .some(let methods):
            Section {
                Picker("找回方式", selection: $method) {
                    ForEach(methods, id: \.self) { method in
                        Text(method.recoveryTitle).tag(method)
                    }
                }
                .disabled(operation != nil)
                .onChange(of: method) { _, newMethod in
                    code = ""
                    errorMessage = nil
                    if newMethod == .sms, captcha == nil, resendDates[.sms] == nil {
                        run { try await refreshCaptcha() }
                    }
                }

                switch method {
                case .sms:
                    inputLayout {
                        TextField("区号", text: $countryCode)
                            .accessibilityLabel("区号")
                            .frame(width: typeSize.isAccessibilitySize ? nil : 64)
                        TextField("绑定的手机号", text: $phone)
                            .textContentType(.telephoneNumber)
                        #if os(iOS) || os(visionOS)
                            .keyboardType(.phonePad)
                        #endif
                    }
                    if resendDates[.sms] == nil {
                        captchaFields
                    }
                    HStack(spacing: 12) {
                        verificationCodeField("短信验证码")
                            .disabled(sentCodeMethod != .sms)
                        sendVerificationButton("发送短信验证码")
                            .font(.subheadline)
                            .buttonStyle(.borderless)
                            .layoutPriority(1)
                    }
                case .email:
                    TextField("绑定的邮箱", text: $email)
                        .textContentType(.emailAddress)
                        .fiveEggsNoCapitalization()
                        .autocorrectionDisabled()
                    #if os(iOS) || os(visionOS)
                        .keyboardType(.emailAddress)
                    #endif
                case .enterpriseWeChat:
                    EmptyView()
                }

                if method != .sms {
                    sendVerificationButton(method == .email ? "发送验证邮件" : "发送验证码")
                }
            }

            if method == .email, hasSentVerificationEmail {
                Section {
                    Label(isReview ? "演示验证邮件已发送" : "验证邮件已发送", systemImage: "checkmark.circle.fill")
                } footer: {
                    Text(isReview ? "正式找回流程会在浏览器中打开邮件链接，完成密码重置。" : "请打开学校邮件中的链接，在浏览器中完成密码重置。")
                }
            } else if sentCodeMethod == method {
                if method != .sms {
                    Section {
                        verificationCodeField("验证码")
                    }
                }
                Section {
                    Button(action: verifyCode) {
                        Text("验证")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(operation != nil || code.trimmedForRecovery.isEmpty)
                }
            }
        }
    }

    private func sendVerificationButton(_ title: LocalizedStringKey) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = max(0, Int(ceil(resendDates[method]?.timeIntervalSince(context.date) ?? 0)))
            Button(action: sendVerification) {
                if seconds > 0 {
                    Text("\(seconds) 秒后可重发")
                } else {
                    Text(title)
                }
            }
            .disabled(operation != nil || seconds > 0 || !canSendVerification)
        }
    }

    private func verificationCodeField(_ title: LocalizedStringKey) -> some View {
        TextField(title, text: $code)
            .textContentType(.oneTimeCode)
            .fiveEggsNoCapitalization()
            .autocorrectionDisabled()
    }

    @ViewBuilder
    private var passwordSection: some View {
        if let passwordRules, !passwordRules.isEmpty {
            Section("学校密码要求") {
                ForEach(Array(passwordRules.enumerated()), id: \.offset) { _, rule in
                    Text(verbatim: rule)
                }
            }
        }
        if !needsOfficialRecovery {
            Section("设置新密码") {
                SecureField("新密码", text: $password)
                    .textContentType(.newPassword)
                SecureField("再次输入新密码", text: $confirmation)
                    .textContentType(.newPassword)
                if !confirmation.isEmpty, password != confirmation {
                    Text("两次输入的密码不一致。")
                        .foregroundStyle(.red)
                }
                Button("重置密码", action: resetPassword)
                    .disabled(password.isEmpty || password != confirmation)
            }
        }
    }

    private var canSubmitCaptcha: Bool {
        captcha != nil && !captchaAnswer.trimmedForRecovery.isEmpty
    }

    private var canSendVerification: Bool {
        switch method {
        case .sms:
            canSubmitCaptcha && !countryCode.trimmedForRecovery.isEmpty && !phone.trimmedForRecovery.isEmpty
        case .email:
            !email.trimmedForRecovery.isEmpty
        case .enterpriseWeChat:
            true
        }
    }

    private func run(clearsError: Bool = true, _ action: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        if clearsError { errorMessage = nil }
        operation = Task {
            defer { operation = nil }
            do {
                try await WUSTOperation.recoverPassword.perform {
                    try await AppDebug.measure("passwordRecovery.\(step)") { try await action() }
                }
            } catch {
                if !Task.isCancelled {
                    showError(error)
                }
            }
        }
    }

    private func refreshCaptcha() async throws {
        isLoadingCaptcha = true
        defer { isLoadingCaptcha = false }
        captcha = nil
        captchaAnswer = ""
        if let recovery {
            let challenge = try await recovery.loadCaptcha()
            try Task.checkCancellation()
            guard let image = captchaImage(challenge.image) else { throw WUSTOperation.recoverPassword.failure(for: WUSTFailureReason.business(.invalidImage)) }
            captcha = .school(challenge, image)
        } else {
            captcha = .review("4826")
        }
    }

    private func identifyAccount() {
        guard operation == nil, let captcha, canSubmitCaptcha else { return }
        let answer = captchaAnswer
        let enteredAccount = account.trimmedForRecovery
        guard !enteredAccount.isEmpty else { return }
        step = .verification
        run {
            self.captcha = nil
            captchaAnswer = ""
            do {
                let availableMethods: [Method]
                switch captcha {
                case .school(let challenge, _):
                    guard let recovery else { throw RecoveryError.invalidStep }
                    availableMethods = try await recovery.identifyAccount(enteredAccount, captcha: challenge, answer: answer)
                case .review(let expected):
                    try validateReviewCode(answer, expected: expected)
                    availableMethods = [.sms, .email, .enterpriseWeChat]
                }
                try Task.checkCancellation()
                account = enteredAccount
                methods = availableMethods
                method = availableMethods.first ?? .sms
            } catch {
                guard !Task.isCancelled else { return }
                step = .account
                showError(error)
                try? await refreshCaptcha()
                return
            }
            if method == .sms, methods?.contains(.sms) == true {
                try await refreshCaptcha()
            }
        }
    }

    private func sendVerification() {
        let selected = method
        guard (resendDates[selected] ?? .distantPast) <= .now else { return }
        run {
            do {
                let wait: Int
                switch selected {
                case .sms:
                    guard let captcha else { return }
                    let answer = captchaAnswer
                    self.captcha = nil
                    captchaAnswer = ""
                    switch captcha {
                    case .school(let challenge, _):
                        guard let recovery else { throw RecoveryError.invalidStep }
                        wait = try await recovery.sendSMS(to: phone.trimmedForRecovery,
                            countryCode: countryCode.trimmedForRecovery, captcha: challenge, answer: answer)
                    case .review(let expected):
                        try validateReviewCode(answer, expected: expected)
                        wait = 5
                    }
                case .email:
                    wait = try await recovery?.sendEmail(to: email.trimmedForRecovery) ?? 5
                case .enterpriseWeChat:
                    wait = try await recovery?.sendEnterpriseWeChatCode() ?? 5
                }
                try Task.checkCancellation()
                setResendDate(wait, for: selected)
                if selected == .email {
                    hasSentVerificationEmail = true
                }
                sentCodeMethod = selected == .email ? nil : selected
                code = ""
            } catch {
                if let wait = WUSTOperation.recoverPassword.failure(for: error).retryAfterSeconds {
                    setResendDate(wait, for: selected)
                }
                if selected == .sms, resendDates[.sms] == nil { try? await refreshCaptcha() }
                throw error
            }
        }
    }

    private func setResendDate(_ seconds: Int, for method: Method) {
        resendDates[method] = .now.addingTimeInterval(TimeInterval(max(0, seconds)))
    }

    private func verifyCode() {
        run {
            if let recovery {
                try await recovery.verifyCode(code.trimmedForRecovery, via: method)
            } else {
                try validateReviewCode(code, expected: ReviewDemoState.verificationCode)
            }
            try Task.checkCancellation()
            code = ""
            step = .password
            if let recovery {
                passwordRules = try await recovery.passwordRequirements()
            }
        }
    }

    private func resetPassword() {
        run {
            isSubmittingPassword = true
            defer { isSubmittingPassword = false }
            try await recovery?.resetPassword(to: password, confirmation: confirmation)
            try Task.checkCancellation()
            password = ""
            confirmation = ""
            step = .complete
        }
    }

    private func validateReviewCode(_ code: String, expected: String) throws {
        guard code.trimmedForRecovery == expected else {
            throw RecoveryError.rejected(code: "review", message: String(localized: "演示验证码有误，请检查后重试。"), retryAfterSeconds: nil)
        }
    }

    @ViewBuilder
    private func captchaLabel(_ captcha: Captcha) -> some View {
        switch captcha {
        case .school(_, let image):
            image
                .resizable()
                .interpolation(.none)
                .scaledToFit()
        case .review(let code):
            Text(verbatim: code)
                .font(.body.monospaced().bold())
                .tracking(4)
        }
    }

    private func showError(_ error: Error) {
        switch error {
        case let failure as WUSTFailure:
            if failure.recovery == .verifyInBrowser { needsOfficialRecovery = true }
            errorMessage = campusErrorMessage(failure)
        case RecoveryError.invalidInput:
            errorMessage = String(localized: "请检查输入后重试。")
        case RecoveryError.additionalIdentityVerificationRequired:
            needsOfficialRecovery = true
            errorMessage = String(localized: "学校要求额外的身份验证，请前往学校页面继续。")
        case RecoveryError.rejected, RecoveryError.passwordRejected:
            errorMessage = WUSTOperation.recoverPassword.failure(for: error).localizedDescription
        case is URLError:
            errorMessage = String(localized: "无法连接学校服务，请检查网络后重试。")
        default:
            errorMessage = WUSTOperation.recoverPassword.failure(for: error).localizedDescription
        }
    }

    private func captchaImage(_ data: Data) -> Image? {
        #if canImport(UIKit)
        UIImage(data: data).map { Image(uiImage: $0) }
        #elseif canImport(AppKit)
        NSImage(data: data).map { Image(nsImage: $0) }
        #endif
    }
}

private extension AuthServerPasswordRecoveryMethod {
    var recoveryTitle: LocalizedStringKey {
        switch self {
        case .sms: "手机短信"
        case .email: "邮箱"
        case .enterpriseWeChat: "企业微信"
        }
    }
}

private extension String {
    var trimmedForRecovery: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
