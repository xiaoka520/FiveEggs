import Foundation
import LocalAuthentication
import OSLog
import SwiftData
import SwiftUI
import WebKit
import WUSTFoundation

@MainActor
struct LoginView: View {
    @Environment(\.destructiveForeground) private var destructiveForeground
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(CloudSync.self) private var cloudSync: CloudSync?
    @Query(sort: [
        SortDescriptor(\WUSTAccount.lastLoginAt, order: .reverse),
        SortDescriptor(\WUSTAccount.studentID)
    ])
    private var savedAccounts: [WUSTAccount]

    private let logger = Logger(subsystem: "top.listfx.FiveEggs", category: "Login")
    private let onAuthenticated: (WUSTLoginClient, StudentProfile, Data?) -> Void

    @Binding private var widgetRoute: CampusWidgetKind?

    init(widgetRoute: Binding<CampusWidgetKind?> = .constant(nil), onAuthenticated: @escaping (WUSTLoginClient, StudentProfile, Data?) -> Void) {
        self.onAuthenticated = onAuthenticated
        _widgetRoute = widgetRoute
    }

    enum LoginMethod: CaseIterable {
        case studentID
        case sms

        var title: LocalizedStringResource {
            switch self {
            case .studentID:
                LocalizedStringResource("学号登录")
            case .sms:
                LocalizedStringResource("短信登录")
            }
        }
    }

    private enum LoginField: Hashable {
        case studentID, password, phoneNumber, smsCode
    }

    // MARK: - 表单状态

    @State private var loginOrder: LoginMethod = .studentID
    @State private var studentID = ""
    @State private var silentPasskeyAccount: String?
    @State private var password = ""
    @State private var showsPassword = false
    @State private var phoneNumber = ""
    @State private var smsCode = ""
    @FocusState private var focusedField: LoginField?
    @AppStorage(LegalDocument.acceptanceKey) private var acceptedRevisions = ""
    @State private var agreesToPolicies = false
    @State private var agreementPage: AgreementPage?
    @State private var showsPasswordRecovery = false
    @State private var showsNetworkSettings = false
    @State private var showsCloudSettings = false
    private enum AgreementPage: String, Identifiable {
        case terms, privacy

        var id: Self { self }
    }

    private var hasAcceptedCurrentAgreements: Bool {
        acceptedRevisions == LegalDocument.revisions
    }

    private var canProceedWithAgreement: Bool {
        hasAcceptedCurrentAgreements || agreesToPolicies
    }

    // MARK: - 流程状态

    @State private var showsReviewDemo = false
    @AccessibilityFocusState(for: .voiceOver) private var errorFocused: Bool
    @State private var loginError: LocalizedStringKey?
    @State private var isSigningIn = false
    @State private var isSendingCode = false
    @State private var remaining = 0  // 验证码剩余时间
    private struct SMSLogin {
        let id: UUID
        let target: String
        let verifiedStudentID: String?
        let client: WUSTLoginClient
    }

    @State private var smsLogin: SMSLogin?
    @State private var smsSendID: UUID?
    @State private var passwordShake = 0
    @State private var webFallbackStudentID: String?
    @State private var webLogin: OfficialTeachingLogin?
    @State private var isCheckingWebLogin = false
    @State private var coordinator = LoginCoordinator()

    private struct OfficialTeachingLogin: Identifiable {
        let id = UUID()
        let studentID: String
    }

    private static func accountDigits(_ value: String) -> String {
        value.filter { "0123456789".contains($0) }
    }

    // Never turn an old, nonnumeric account into a different account during autofill.
    private static func restoredAccount(_ value: String) -> String {
        let id = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return accountDigits(id) == id ? id : ""
    }

    private var trimmedStudentID: String {
        Self.restoredAccount(studentID)
    }

    private var trimmedPhoneNumber: String {
        Self.restoredAccount(phoneNumber)
    }

    private var webLoginStudentID: String? {
        guard loginOrder == .studentID, trimmedStudentID != ReviewDemoView.username else { return nil }
        #if os(macOS)
        return trimmedStudentID
        #else
        return webFallbackStudentID == trimmedStudentID ? webFallbackStudentID : nil
        #endif
    }

    private var canSignIn: Bool {
        guard canProceedWithAgreement, !isSigningIn, !isSendingCode else { return false }
        if coordinator.pending != nil { return true }

        switch loginOrder {
        case .studentID:
            return !trimmedStudentID.isEmpty && !password.isEmpty
        case .sms:
            return smsCode.count == 6 && smsLogin?.target == trimmedPhoneNumber
        }
    }

    private var canSendCode: Bool {
        canProceedWithAgreement && coordinator.pending == nil && remaining == 0 && !isSendingCode && !isSigningIn
            && !trimmedPhoneNumber.isEmpty && trimmedPhoneNumber != ReviewDemoView.username
    }

    private var passkeyLookupAccount: String? {
        guard loginOrder == .studentID, !trimmedStudentID.isEmpty else { return nil }
        return trimmedStudentID
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                let compact = proxy.size.width >= 500 && proxy.size.height < 500 && !typeSize.isAccessibilitySize
                let layout = compact ? AnyLayout(HStackLayout(spacing: 20)) : AnyLayout(VStackLayout(spacing: 24))
                ScrollView {
                    layout {
                        header(hideLogo: !compact && focusedField != nil && proxy.size.height < 500)
                            .frame(maxWidth: compact ? min(220, proxy.size.width * 0.33) : nil)
                            .padding(.bottom, compact ? 0 : 8)
                        loginFields(compact: compact)
                            .frame(maxWidth: 392)
                    }
                    .padding(.horizontal, compact ? 16 : 24)
                    .padding(.vertical, compact ? 10 : (proxy.size.height < 620 ? 12 : 32))
                    .frame(maxWidth: compact ? 664 : 440)
                    // 键盘弹出/收起会改变可用高度，内容需要重新居中。SwiftUI 默认把这种位移
                    // 下放给每个叶子视图各自插值（灰底、描边、输入框、按钮底色……），
                    // 动画来源不一致时就会互相错开；几何分组让整块内容作为一个整体平移
                    .geometryGroup()
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                #if !os(visionOS)
                .scrollDismissesKeyboard(.interactively)
                #endif
                .scrollBounceBehavior(.basedOnSize)
            }
            if !scrollsHelpButtons {
                helpButtons
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 8)
            }
        }
        .background(AppPaletteBackground())
        #if os(iOS)
        .fullScreenCover(isPresented: $showsReviewDemo) {
            ReviewDemoView(widgetRoute: $widgetRoute)
        }
        #else
        .sheet(isPresented: $showsReviewDemo) {
            ReviewDemoView(widgetRoute: $widgetRoute)
        }
        #endif
        .sheet(item: $webLogin) { login in
            officialLoginSheet(login)
        }
        .sheet(item: $coordinator.verification) { model in
            SecondaryVerificationView(model: model)
        }
        .sheet(isPresented: $showsPasswordRecovery) {
            PasswordRecoveryView(account: trimmedStudentID, isReview: trimmedStudentID == ReviewDemoView.username) { account in
                resetSMSLogin()
                coordinator.pending = nil
                loginOrder = .studentID
                studentID = Self.restoredAccount(account)
                password = ""
                showsPassword = false
                loginError = nil
                showsPasswordRecovery = false
            }
        }
        .sheet(isPresented: $showsCloudSettings) {
            if let cloudSync {
                ViewportNavigationSheet {
                    CloudSyncSettingsView(sync: cloudSync, studentID: nil)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("完成") { showsCloudSettings = false }
                            }
                        }
                }
            }
        }
        .sheet(isPresented: $showsNetworkSettings) {
            ContentSizedSheet {
                NetworkSettingsView {
                    resetSMSLogin()
                    loginError = nil
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { showsNetworkSettings = false }
                    }
                }
            }
        }
        .sheet(item: $agreementPage) { page in
            ContentSizedSheet {
                Group {
                    switch page {
                    case .terms: TermsView()
                    case .privacy: PrivacyPolicyView()
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { agreementPage = nil }
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : .snappy, value: loginOrder)
        .animation(reduceMotion ? nil : .snappy, value: loginError)
        #if !os(visionOS)
        .sensoryFeedback(.error, trigger: loginError) { _, newValue in
            newValue != nil
        }
        #endif
        .task(id: passkeyLookupAccount) { [account = passkeyLookupAccount] in
            guard !Task.isCancelled, account == passkeyLookupAccount else { return }
            refreshSilentPasskey(for: account)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshSilentPasskey(for: passkeyLookupAccount) }
        }
        // 倒计时挂在根视图：切到学号登录、验证码输入框被移除时也不会暂停
        .task(id: remaining > 0) {
            while remaining > 0 {
                do {
                    try await Task.sleep(for: .seconds(1))
                    remaining -= 1
                } catch {
                    return
                }
            }
        }
        .onChange(of: loginOrder) { _, method in
            coordinator.pending = nil
            resetSMSLogin()
            showsPassword = false
            if method == .sms && phoneNumber.isEmpty {
                phoneNumber = studentID
            }
        }
        .onChange(of: studentID) { old, value in
            let digits = Self.accountDigits(value)
            if value != digits { studentID = digits }
            if Self.accountDigits(old) != digits { coordinator.pending = nil }
        }
        .onChange(of: phoneNumber) { old, value in
            let digits = Self.accountDigits(value)
            if value != digits { phoneNumber = digits }
            guard Self.accountDigits(old) != digits else { return }
            coordinator.pending = nil
            resetSMSLogin()
        }
        .onAppear {
            if studentID.isEmpty, let account = savedAccounts.first {
                studentID = Self.restoredAccount(account.studentID)
            }
        }
    }

    private func recordAgreementAcceptance() {
        acceptedRevisions = LegalDocument.revisions
    }

    private var scrollsHelpButtons: Bool {
        #if os(iOS)
        typeSize.isAccessibilitySize || focusedField != nil
        #else
        typeSize.isAccessibilitySize
        #endif
    }

    private var helpButtons: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 20))
        return layout {
            helpButton("忘记密码", presenting: $showsPasswordRecovery)
            helpButton("网络设置", presenting: $showsNetworkSettings)
            if cloudSync != nil {
                helpButton("iCloud 同步", presenting: $showsCloudSettings)
            }
        }
        .font(.footnote)
        .disabled(isSigningIn || isSendingCode)
    }

    private func helpButton(_ title: LocalizedStringKey, presenting: Binding<Bool>) -> some View {
        Button {
            focusedField = nil
            presenting.wrappedValue = true
        } label: {
            Text(title)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
    }

    private var agreementNotice: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            HStack(spacing: 4) {
                if !hasAcceptedCurrentAgreements {
                    Button {
                        agreesToPolicies.toggle()
                    } label: {
                        Image(systemName: agreesToPolicies ? "checkmark.circle.fill" : "circle")
                            .font(.body)
                            .foregroundStyle(agreesToPolicies ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("同意用户服务协议及隐私政策")
                    .accessibilityInputLabels([Text("同意用户服务协议及隐私政策"), Text("同意协议")])
                    .accessibilityValue(agreesToPolicies ? "已勾选" : "未勾选")
                    .disabled(isSigningIn || isSendingCode)
                }

                Text(hasAcceptedCurrentAgreements ? "登录即同意" : "我已阅读并同意")
                    .foregroundStyle(.secondary)
            }
            Button { agreementPage = .terms } label: { Text("用户服务协议").foregroundStyle(.tint).underline() }
            if !typeSize.isAccessibilitySize { Text("及").foregroundStyle(.secondary) }
            Button { agreementPage = .privacy } label: { Text("隐私政策").foregroundStyle(.tint).underline() }
        }
        .font(.footnote)
        .buttonStyle(.plain)
    }

    private func officialLoginSheet(_ login: OfficialTeachingLogin) -> some View {
        OfficialTeachingLoginSheet(studentID: login.studentID, loginError: $loginError) {
            webLogin = nil
        } verify: { webView in
            await LoginDiagnostics.attempt("web") { await verifyOfficialLogin(login, webView: webView) }
        }
    }

    // MARK: - 页面分区

    private func loginFields(compact: Bool) -> some View {
        VStack(spacing: compact ? 12 : 24) {
            formCard

            VStack(spacing: compact ? 8 : 14) {
                agreementNotice
                signInButton
                if let account = passkeyLookupAccount, silentPasskeyAccount == account {
                    Button {
                        isSigningIn = true
                        loginError = nil
                        focusedField = nil
                        Task {
                            defer { isSigningIn = false }
                            await LoginDiagnostics.attempt("passkey") { await signInWithPasskey(account: account) }
                        }
                    } label: {
                        Image(systemName: LoginBiometrics.symbol)
                            .font(.system(size: 30))
                            .frame(minWidth: 52, minHeight: 52)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(LoginBiometrics.title)
                    .help(LoginBiometrics.title)
                    .disabled(!canProceedWithAgreement || isSigningIn || isSendingCode)
                }
                if let loginError {
                    errorBanner(loginError)
                }
                if let studentID = webLoginStudentID {
                    Button("打开学校网页登录") {
                        // Preparing the sheet must remain cheap. Its browser is
                        // created only when the sheet content is displayed.
                        coordinator.pending = nil
                        webLogin = OfficialTeachingLogin(studentID: studentID)
                    }
                    .disabled(!canProceedWithAgreement || studentID.isEmpty || isSigningIn || isSendingCode)
                }
            }
            if scrollsHelpButtons { helpButtons }
        }
    }

    private func header(hideLogo: Bool) -> some View {
        VStack(spacing: 18) {
            if !hideLogo { LoginBrandMark() }

            VStack(spacing: 6) {
                Text("五颗蛋")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                Text("使用学校统一身份认证账号登录")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var formCard: some View {
        VStack(spacing: 12) {
            Group {
                if typeSize.isAccessibilitySize {
                    ForEach(LoginMethod.allCases, id: \.self) { method in
                        Button {
                            loginOrder = method
                        } label: {
                            HStack {
                                Text(method.title)
                                Spacer()
                                if loginOrder == method {
                                    Image(systemName: "checkmark").accessibilityHidden(true)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(loginOrder == method ? .isSelected : [])
                    }
                } else {
                    Picker(LocalizedStringResource("登录方式"), selection: $loginOrder) {
                        ForEach(LoginMethod.allCases, id: \.self) { method in
                            Text(method.title).tag(method)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
            .disabled(isSigningIn)
            .padding(.bottom, 4)

            switch loginOrder {
            case .studentID:
                studentIDFields
            case .sms:
                smsFields
            }
        }
        .loginFormCard()
    }

    @ViewBuilder
    private var studentIDFields: some View {
        LoginInputRow(systemImage: "person.fill", isFocused: focusedField == .studentID) {
            Group {
                let field = TextField("学号", text: $studentID)
                if typeSize.isAccessibilitySize {
                    field.font(.body.monospacedDigit()).minimumScaleFactor(0.55)
                } else {
                    field
                }
            }
            .accessibilityIdentifier("login.studentID")
            #if !os(macOS)
            .keyboardType(.asciiCapableNumberPad)
            #endif
            .textContentType(.username)
            .fiveEggsNoCapitalization()
            .autocorrectionDisabled()
            .submitLabel(.next)
            .focused($focusedField, equals: .studentID)
            .onSubmit { focusedField = .password }
        }

        LoginInputRow(systemImage: "lock.fill", isFocused: focusedField == .password) {
            Group {
                if showsPassword {
                    TextField("密码", text: $password)
                        .fiveEggsNoCapitalization()
                        .autocorrectionDisabled()
                } else {
                    SecureField(LocalizedStringResource("密码"), text: $password)
                        .accessibilityIdentifier("login.password")
                }
            }
            .textContentType(.password)
            .submitLabel(.go)
            .focused($focusedField, equals: .password)
            .onSubmit { signIn() }
        } accessory: {
            Button {
                showsPassword.toggle()
            } label: {
                Image(systemName: showsPassword ? "eye" : "eye.slash")
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(showsPassword ? "隐藏密码" : "显示密码")
            .disabled(isSigningIn)
        }
        .keyframeAnimator(initialValue: CGFloat.zero, trigger: passwordShake) { row, offset in
            row.offset(x: offset)
        } keyframes: { _ in
            LinearKeyframe(-16, duration: 0.05)
            LinearKeyframe(16, duration: 0.08)
            LinearKeyframe(-14, duration: 0.07)
            LinearKeyframe(14, duration: 0.07)
            LinearKeyframe(-11, duration: 0.07)
            LinearKeyframe(11, duration: 0.07)
            LinearKeyframe(-7, duration: 0.07)
            LinearKeyframe(7, duration: 0.07)
            LinearKeyframe(0, duration: 0.06)
        }
    }

    @ViewBuilder
    private var smsFields: some View {
        LoginInputRow(
            systemImage: phoneNumber.hasPrefix("1") ? "phone.fill" : "person.fill",
            isFocused: focusedField == .phoneNumber
        ) {
            TextField("学号/手机号", text: $phoneNumber)
                .accessibilityInputLabels([Text("学号/手机号"), Text("手机号"), Text("学号")])
                #if !os(macOS)
                .keyboardType(.asciiCapableNumberPad)
                #endif
                .textContentType(.telephoneNumber)
                .fiveEggsNoCapitalization()
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($focusedField, equals: .phoneNumber)
                .disabled(isSigningIn)
                .onSubmit { focusedField = .smsCode }
        }

        LoginInputRow(systemImage: "message.fill", isFocused: focusedField == .smsCode) {
            TextField("验证码", text: smsCodeBinding)
                #if !os(macOS)
                .keyboardType(.numberPad)
                #endif
                .textContentType(.oneTimeCode)
                .focused($focusedField, equals: .smsCode)
        } accessory: {
            Divider()
                .frame(height: 24)
            sendCodeButton
        }
    }

    private var sendCodeButton: some View {
        Button(action: sendSMSCode) {
            Group {
                if isSendingCode {
                    ProgressView()
                        .controlSize(.small)
                } else if remaining > 0 {
                    Text("\(remaining)s")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText(countsDown: true))
                } else {
                    Text("获取验证码")
                }
            }
            .font(.subheadline.weight(.semibold))
            .frame(minWidth: 76)
        }
        .accessibilityLabel("获取验证码")
        .accessibilityValue(isSendingCode ? Text("正在发送") : remaining > 0 ? Text("\(remaining) 秒后可重新获取") : Text(""))
        .disabled(!canSendCode)
        .animation(reduceMotion ? nil : .snappy, value: remaining)
    }

    private var signInButton: some View {
        Button(action: signIn) {
            HStack(spacing: 8) {
                if isSigningIn {
                    ProgressView()
                        .tint(.white)
                    Text("正在登录…")
                } else {
                    Text(coordinator.pending == nil ? "登录" : "重试读取账号")
                }
            }
        }
        .accessibilityIdentifier("login.submit")
        .buttonStyle(LoginPrimaryButtonStyle(isLoading: isSigningIn, isActive: canSignIn))
        .disabled(!canSignIn)
        .animation(reduceMotion ? nil : .snappy, value: isSigningIn)
    }

    private func errorBanner(_ message: LocalizedStringKey) -> some View {
        Label(message, systemImage: "exclamationmark.circle.fill")
            .font(.footnote.weight(.medium))
            .foregroundStyle(destructiveForeground)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                Color.red.opacity(0.1),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .transition(.move(edge: .top).combined(with: .opacity))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(message))
            .accessibilityIdentifier("login.error")
            .accessibilityFocused($errorFocused)
            .onChange(of: message, initial: true) { _, _ in errorFocused = true }
    }

    private var smsCodeBinding: Binding<String> {
        Binding(
            get: { smsCode },
            set: { input in
                smsCode = String(input.filter { "0123456789".contains($0) }.prefix(6))
            }
        )
    }
}

// MARK: - 登录流程

private extension LoginView {
    func signIn() {
        guard canSignIn else { return }
        loginError = nil
        focusedField = nil
        showsPassword = false
        isSigningIn = true
        let method = loginOrder

        Task {
            defer { isSigningIn = false }
            if let pending = coordinator.pending {
                await finish(pending)
                return
            }
            webFallbackStudentID = nil
            switch method {
            case .studentID:
                await LoginDiagnostics.attempt("studentID") { await signInWithStudentID() }
            case .sms:
                await LoginDiagnostics.attempt("sms", id: smsLogin?.id ?? UUID()) { await signInWithSMS() }
            }
        }
    }

    func signInWithStudentID() async {
        let submittedStudentID = trimmedStudentID
        let submittedPassword = password
        resetSMSLogin()

        if submittedStudentID == ReviewDemoView.username {
            guard submittedPassword == ReviewDemoView.password else {
                LoginDiagnostics.event("demoRejected")
                loginError = "演示账户密码有误。"
                return
            }
            password = ""
            showsReviewDemo = true
            return
        }

        do {
            let step = try await coordinator.passwordLogin(studentID: submittedStudentID, password: submittedPassword)
            await advance(step)
        } catch let error as WUSTFailure where error.code == .wrongCode || error.code == .otpLimit {
            LoginDiagnostics.event("otp", error: error)
            report(error, operation: "安全令牌验证", fallback: "动态口令未通过，请重试或改用短信。")
        } catch {
            LoginDiagnostics.event("password", error: error)
            switch error {
            case let failure as WUSTFailure where failure.code == .credentials:
                if password == submittedPassword {
                    password = ""
                }
                if !reduceMotion { passwordShake += 1 }
                loginError = "学校拒绝了登录，请检查账号和密码后重试。"
            default:
                report(error, operation: "学号登录", fallback: "学号登录失败，请稍后重试。")
            }
            offerOfficialLogin(for: error, studentID: submittedStudentID)
        }
    }

    private func refreshSilentPasskey(for account: String?) {
        guard let account, LoginBiometrics.isEnabled(for: account),
              (try? SchoolPasskey.silentBinding(studentID: account)) != nil else {
            silentPasskeyAccount = nil
            return
        }
        silentPasskeyAccount = account
    }

    private func signInWithPasskey(account: String) async {
        guard account == trimmedStudentID, loginOrder == .studentID else { return }
        defer {
            if account == passkeyLookupAccount { refreshSilentPasskey(for: account) }
        }
        resetSMSLogin()
        do {
            guard LoginBiometrics.isEnabled(for: account),
                  let binding = try SchoolPasskey.silentBinding(studentID: account) else { return }
            let context = LAContext()
            defer { context.invalidate() }
            context.localizedFallbackTitle = ""
            var availabilityError: NSError?
            guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &availabilityError) else {
                LoginDiagnostics.event("biometricsUnavailable", error: availabilityError)
                loginError = "设备生物识别暂不可用，请使用密码或验证码登录。"
                return
            }
            guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                   localizedReason: String(localized: "验证身份以登录学校账号")) else { return }
            try Task.checkCancellation()
            let step = try await coordinator.passkeyLogin(studentID: account, binding: binding)
            await advance(step)
        } catch is CancellationError {
            LoginDiagnostics.event("cancelled")
        } catch let error as LAError where [.userCancel, .appCancel, .systemCancel].contains(error.code) {
            LoginDiagnostics.event("cancelled")
        } catch {
            LoginDiagnostics.event("passkey", error: error)
            report(error, operation: "学校通行密钥登录", fallback: "密钥登录未完成，请重试或使用密码登录。")
        }
    }

    func resetSMSLogin() {
        smsLogin = nil
        smsSendID = nil
        smsCode = ""
    }

    func signInWithSMS() async {
        guard let login = smsLogin, login.target == trimmedPhoneNumber else {
            LoginDiagnostics.event("missingSMSChallenge")
            loginError = "请先为当前账号获取短信验证码。"
            return
        }
        let code = smsCode

        do {
            let step = try await coordinator.smsLogin(client: login.client, studentID: login.verifiedStudentID, code: code)
            guard smsLogin?.id == login.id, login.target == trimmedPhoneNumber, loginOrder == .sms else { return }
            await advance(step, smsTarget: login.target)
        } catch {
            guard smsLogin?.id == login.id, login.target == trimmedPhoneNumber, loginOrder == .sms else { return }
            LoginDiagnostics.event("sms", error: error)
            report(error, operation: "短信登录", fallback: "短信登录失败，请稍后重试。")
        }
    }

    func sendSMSCode() {
        guard canSendCode else { return }
        guard savedAccounts.contains(where: { $0.encryptedPassword != nil }) else {
            loginOrder = .studentID
            LoginDiagnostics.event("passwordRequired")
            loginError = "请先用学号和密码登录"
            return
        }

        let target = trimmedPhoneNumber
        // A locally saved phone alias does not establish the authenticated student ID.
        let verifiedStudentID = savedAccounts.first { $0.studentID == target }?.studentID
        let id = UUID()
        loginError = nil
        resetSMSLogin()
        smsSendID = id
        isSendingCode = true

        Task {
            defer { isSendingCode = false }
            await LoginDiagnostics.attempt("requestSMS", id: id) {
                do {
                    let client = try await coordinator.sendSMS(target: target, studentID: verifiedStudentID)
                    LoginDiagnostics.event("smsSent")
                    remaining = 120
                    guard smsSendID == id, trimmedPhoneNumber == target, loginOrder == .sms else { return }
                    smsLogin = SMSLogin(id: id, target: target, verifiedStudentID: verifiedStudentID, client: client)
                    focusedField = .smsCode
                } catch {
                    guard smsSendID == id, trimmedPhoneNumber == target, loginOrder == .sms else { return }
                    LoginDiagnostics.event("requestSMS", error: error)
                    report(error, operation: "发送短信验证码", fallback: "验证码发送失败，请稍后重试。")
                }
            }
        }
    }

    private func verifyOfficialLogin(_ login: OfficialTeachingLogin, webView: WKWebView) async {
        loginError = nil
        let studentID = login.studentID
        let submittedPassword = password.isEmpty ? nil : password
        do {
            let attempt = try await coordinator.webLogin(studentID: studentID, password: submittedPassword, webView: webView)
            guard webLogin?.id == login.id else { return }
            await finish(attempt)
        } catch where WUSTOperation.login.failure(for: error).code == .expired {
            LoginDiagnostics.event("web", error: WUSTLoginClientError.notAuthenticated)
            loginError = "请先在学校页面完成登录。"
        } catch {
            LoginDiagnostics.event("web", error: error)
            report(error, operation: "学校网页登录", fallback: "无法验证教务登录，请重试。")
        }
    }

    private func advance(_ step: LoginCoordinator.Step, smsTarget: String? = nil) async {
        switch step {
        case .authenticated(let attempt):
            LoginDiagnostics.event("authenticated")
            await finish(attempt)
        case .incomplete:
            LoginDiagnostics.event("incomplete")
            loginError = smsTarget == nil ? "学校认证未完成，请重新登录。" : "学校短信认证未完成，请重新获取验证码。"
        case .challenge(let attempt, let challenge):
            LoginDiagnostics.event("verificationRequired")
            loginError = nil
            coordinator.verify(attempt, challenge: challenge, label: smsTarget) {
                guard !isSigningIn else { return }
                isSigningIn = true
                Task {
                    defer { isSigningIn = false }
                    await finish(attempt)
                }
            } cancelled: {
                LoginDiagnostics.$requestID.withValue(attempt.requestID) {
                    LoginDiagnostics.event("verificationCancelled")
                }
                resetSMSLogin()
                loginError = "已取消二次验证，请重新登录。"
            }
        }
    }

    private func finish(_ attempt: LoginCoordinator.Attempt) async {
        await LoginDiagnostics.$requestID.withValue(attempt.requestID) {
            await completeLogin(attempt)
        }
    }

    private func completeLogin(_ attempt: LoginCoordinator.Attempt) async {
        let (outcome, client) = await coordinator.finish(attempt, context: modelContext)
        switch outcome {
        case .success(let profile, let avatar):
            LoginDiagnostics.event("success")
            webLogin = nil
            recordAgreementAcceptance()
            onAuthenticated(client, profile, avatar)
        case .retry:
            LoginDiagnostics.event("retry")
            webLogin = nil
            loginError = "学校认证已完成，教务系统暂不可用。恢复后可重试读取账号，无需重新验证。"
        case .passwordRequired(let id):
            LoginDiagnostics.event("passwordRequired")
            studentID = Self.restoredAccount(id)
            password = ""
            loginOrder = .studentID
            loginError = "请先用学号和密码登录"
        case .failed(let error, let saving):
            LoginDiagnostics.event(saving ? "saveAccount" : "profile", error: error)
            if attempt.web {
                switch error {
                case WUSTLoginClientError.studentIDMismatch:
                    loginError = "网页登录的账号与刚才输入的学号不一致。"
                case WUSTLoginClientError.notAuthenticated:
                    loginError = "请先在学校页面完成登录。"
                default:
                    report(error, operation: "学校网页登录", fallback: "无法验证教务登录，请重试。")
                }
            } else if saving {
                report(error, operation: "保存账号", fallback: "无法保存账号，请重试。")
            } else {
                report(error, operation: "读取学生信息", fallback: "无法读取学生信息，请重试。")
            }
        case .cancelled: break
        }
    }

    func offerOfficialLogin(for error: Error, studentID: String) {
        switch error {
        case let failure as WUSTFailure where failure.recovery == .verifyInBrowser || failure.code == .incomplete:
            webFallbackStudentID = studentID
        case AuthServerLoginError.gatewayVerificationRequired,
             AuthServerLoginError.teachingSessionNotEstablished,
             UndergraduateAuthServiceError.cookieMissing,
             UndergraduateAuthServiceError.teachingCookieNotReceived,
             UndergraduateAuthServiceError.teachingCookieScopeMismatch,
             UndergraduateAuthServiceError.cookieCopyFailed,
             UndergraduateAuthServiceError.cookieLostDuringValidation,
             UndergraduateAuthServiceError.sessionRedirected,
             UndergraduateAuthServiceError.invalidSession:
            webFallbackStudentID = studentID
        default:
            break
        }
    }

    func report(_ error: Error, operation: String, fallback: LocalizedStringKey) {
        #if DEBUG
        LoginDiagnostics.record("\(operation) failed \(LoginDiagnostics.failure(error))")
        #endif
        let errorType = String(reflecting: type(of: error))
        let code = (error as NSError).code
        logger.error("\(operation, privacy: .public)失败，类型 \(errorType, privacy: .public)，错误码 \(code, privacy: .public)")

        switch error {
        case AuthServerCredentialError.accountFrozen:
            loginError = "学校账号已冻结或锁定，请按学校统一认证页面的提示处理。"
        case AuthServerCredentialError.invalidCredentials:
            loginError = "账号或密码错误，请检查后重试。"
        case SliderCaptchaError.rejected:
            loginError = "学校滑块验证失败，请重试。"
        case AuthServerLoginError.smsCodeRejected:
            loginError = "学校未接受验证码，请检查后重试。"
        case AuthServerLoginError.loginNotCompleted, WUSTLoginClientError.notAuthenticated:
            loginError = "学校认证未完成，请重新登录。"
        case WUSTLoginClientError.verificationNotPending:
            loginError = "请重新获取短信验证码。"
        case is WUSTFailure, is AuthServerLoginError, is AuthServerPasskeyError, is WUSTLoginClientError,
             is StudentInfoServiceError, is StudentInfoParserError:
            loginError = LocalizedStringKey(campusErrorMessage(error))
        case let error as UndergraduateAuthServiceError:
            loginError = error.errorDescription.map { LocalizedStringKey($0) } ?? fallback
        case let error as WUSTNetworkError:
            loginError = error.errorDescription.map { LocalizedStringKey($0) } ?? fallback
        case let networkError as URLError:
            loginError = networkError.code == .timedOut
                ? "连接学校服务超时，请重试。"
                : "无法连接学校服务，请检查网络后重试。"
        default:
            loginError = fallback
        }
    }
}

// MARK: - 组件

private struct OfficialTeachingLoginSheet: View {
    let studentID: String
    @Binding var loginError: LocalizedStringKey?
    let close: () -> Void
    let verify: (WKWebView) async -> Void

    @State private var browser = WebKitBrowserOwner()
    @Environment(\.destructiveForeground) private var destructiveForeground
    @State private var isCheckingWebLogin = false

    var body: some View {
        ViewportNavigationSheet {
            VStack(spacing: 8) {
                Text("在学校页面完成登录，进入教务系统后点「验证登录」。")
                    .font(.footnote)
                    .padding(.horizontal)
                ToolLoginBrowser(webView: browser.webView, url: UndergraduateWebLogin.entryURL, loadState: browser.loadState)
                    .id(browser.preparation)
                if let loginError {
                    Label(loginError, systemImage: "exclamationmark.circle.fill")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(destructiveForeground)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .padding(.horizontal)
                }
            }
            .navigationTitle("学校网页登录")
            .fiveEggsSheetTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { close() }
                        .disabled(isCheckingWebLogin)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("验证登录") {
                        guard let webView = browser.webView, !isCheckingWebLogin else { return }
                        isCheckingWebLogin = true
                        Task {
                            defer { isCheckingWebLogin = false }
                            await verify(webView)
                        }
                    }
                    .disabled(isCheckingWebLogin || browser.webView == nil)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 640, minHeight: 480, idealHeight: 620)
        #endif
        .interactiveDismissDisabled(isCheckingWebLogin)
        .onAppear { loginError = nil }
        .task(id: browser.preparation) {
            guard browser.webView == nil else { return }
            browser.prepare { UndergraduateWebLogin.makeWebView() }
        }
    }
}

extension View {
    func loginFormCard() -> some View {
        self
            .padding(16)
            .background(
                Color.fiveEggsSecondarySystemGroupedBackground,
                in: RoundedRectangle(cornerRadius: 30, style: .continuous)
            )
    }
}

/// 输入行：前置图标 + 输入框 + 可选的尾部控件，聚焦时描边高亮
struct LoginInputRow<Field: View, Accessory: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let systemImage: String
    private let isFocused: Bool
    private let field: Field
    private let accessory: Accessory

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 22

    init(
        systemImage: String,
        isFocused: Bool,
        @ViewBuilder field: () -> Field,
        @ViewBuilder accessory: () -> Accessory
    ) {
        self.systemImage = systemImage
        self.isFocused = isFocused
        self.field = field()
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(isFocused ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: typeSize.isAccessibilitySize ? min(iconWidth, 32) : iconWidth)
                .accessibilityHidden(true)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                // 动画只挂在图标上，不再包住整行的位置和尺寸
                .animation(.easeOut(duration: 0.18), value: isFocused)
                .animation(reduceMotion ? nil : .snappy, value: systemImage)
                .accessibilityHidden(true)

            field
            accessory
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 56)
        .background(
            Color.fiveEggsTertiarySystemFill,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.tint, lineWidth: 1.5)
                // 聚焦动画只作用于描边透明度，位置和尺寸始终跟随外层（键盘）的动画
                .animation(.easeOut(duration: 0.18)) { content in
                    content.opacity(isFocused ? 1 : 0)
                }
        }
        // 灰底、描边、输入框锁成一个整体移动
        .geometryGroup()
    }
}

extension LoginInputRow where Accessory == EmptyView {
    init(systemImage: String, isFocused: Bool, @ViewBuilder field: () -> Field) {
        self.init(systemImage: systemImage, isFocused: isFocused, field: field, accessory: { EmptyView() })
    }
}

/// 主按钮：常态实心，登录中换成原来的流光动画
struct LoginPrimaryButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appPalette) private var palette
    let isLoading: Bool
    let isActive: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        return configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background {
                // 圆角直接画在底色上，不再用 clipShape 裁整个按钮：
                // 遮罩和色块是两层，移动时各自插值就会露出一圈错位的边
                if isLoading {
                    LoginShimmerFill()
                        .clipShape(shape)
                } else {
                    shape.fill(palette.buttonFill)
                }
            }
            .opacity(isActive || isLoading ? 1 : 0.45)
            // 按压动画只作用于缩放，不接管按钮的位移
            .animation(.snappy(duration: 0.2)) { content in
                content.scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            }
            .geometryGroup()
    }
}

private struct LoginShimmerFill: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appPalette) private var palette

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let elapsed = context.date.timeIntervalSinceReferenceDate
            let phase = elapsed.truncatingRemainder(dividingBy: 1.6) / 1.6
            let highlight = reduceMotion ? 0.5 : phase * 2 - 0.5

            let fill = palette.buttonFill
            let shadow = fill.mix(with: .black, by: 0.25, in: .device)
            LinearGradient(
                colors: [shadow, fill, shadow],
                startPoint: UnitPoint(x: highlight - 0.5, y: 0.5),
                endPoint: UnitPoint(x: highlight + 0.5, y: 0.5)
            )
        }
    }
}

private struct LoginBrandMark: View {
    var body: some View {
        Image("AppIconDisplay")
            .resizable()
            .scaledToFit()
            .frame(width: 72, height: 72)
            .clipShape(.rect(cornerRadius: 16))
            .accessibilityHidden(true)
    }
}

#Preview {
    LoginView { _, _, _ in }
        .modelContainer(for: WUSTAccount.self, inMemory: true)
}

#Preview("深色模式") {
    LoginView { _, _, _ in }
        .modelContainer(for: WUSTAccount.self, inMemory: true)
        .preferredColorScheme(.dark)
}


private struct ReviewDemoView: View {
    static let username = "0000000000"
    static let password = "FiveEggsReview2026"

    @Environment(\.dismiss) private var dismiss
    @State private var review = ReviewDemoState()
    @State private var timetable = TimetableModel.demo
    @State private var laundry = LaundrySession()
    @State private var theme = AppTheme.system
    @Binding var widgetRoute: CampusWidgetKind?

    var body: some View {
        Group {
            #if os(macOS)
            ReviewAppearance { NavigationStack { tabs } }
            #else
            ReviewAppearance { tabs }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 680, minHeight: 580)
        #endif
        .environment(review)
        .defaultAppStorage(review.defaults)
        .onAppear {
            #if os(iOS)
            PhoneOrientation.demoDefaults = review.defaults
            #endif
            FiveEggsRuntime.shared.beginReviewDemo(timetable: timetable)
        }
        .onDisappear {
            #if os(iOS)
            PhoneOrientation.demoDefaults = nil
            #endif
            FiveEggsRuntime.shared.endReviewDemo()
            review.finish()
        }
    }

    private var tabs: some View {
        StudentTabs(student: .demo, theme: $theme, widgetRoute: $widgetRoute, timetable: timetable, laundry: laundry,
                    isDemo: true, onSignOut: { dismiss() })
            .preferredColorScheme(theme.colorScheme)
    }
}
