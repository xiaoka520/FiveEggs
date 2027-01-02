import Foundation
import OSLog
import SwiftUI
import WUSTFoundation

// MARK: - Model

/// Drives the school's secondary verification (reAuth) on *the same* `WUSTLoginClient` that
/// submitted the password. The client keeps its cookies and the pending challenge; this model
/// only orchestrates which method is used and what the sheet shows.
///
/// Sensitive material (OTP seed, `otpauth://` link, QR bytes, verification codes) lives in
/// memory only and is never logged, persisted to SwiftData / UserDefaults / iCloud, or written
/// to disk. The confirmed secret is kept by WUSTFoundation in the Keychain.
@MainActor
@Observable
final class SecondaryVerificationModel: Identifiable {
    enum Stage: Equatable {
        /// Choose a method and enter / send a code.
        case verify
        /// Re-bind or recover an OTP token: send a binding code, get the QR, save it to the
        /// authenticator, then confirm with the current six digits.
        case bindToken
    }

    enum Method: Hashable {
        case otp, sms, weCom

        var title: LocalizedStringKey {
            switch self {
            case .otp: "安全令牌"
            case .sms: "短信验证"
            case .weCom: "企业微信"
            }
        }

        var systemImage: String {
            switch self {
            case .otp: "key.horizontal"
            case .sms: "message"
            case .weCom: "building.2"
            }
        }

        var reAuth: AuthServerReAuthMethod {
            switch self {
            case .otp: .otp
            case .sms: .sms
            case .weCom: .weCom
            }
        }

        init(_ reAuth: AuthServerReAuthMethod) {
            switch reAuth {
            case .otp: self = .otp
            case .weCom: self = .weCom
            default: self = .sms
            }
        }
    }

    /// Where the sheet is shown. Login attaches a fresh challenge; background recovery attaches
    /// one that needs a human after silent OTP could not pass it.
    enum Source: Equatable {
        case login
        case recovery
        case settings
    }

    struct BindingOptions: Equatable {
        let phoneAvailable: Bool
        let emailAvailable: Bool
        let maskedPhone: String?
        let maskedEmail: String?

        init(_ options: AuthServerReAuthService.OTPBindingOptions) {
            phoneAvailable = options.phoneAvailable
            emailAvailable = options.emailAvailable
            maskedPhone = options.maskedPhone
            maskedEmail = options.maskedEmail
        }
    }

    /// Readiness of a code-based method (SMS / WeCom). A code may only be submitted after the
    /// school confirmed a send for *that* method, so a code is never posted to another method.
    enum CodeReadiness: Equatable {
        /// No code requested yet for this method.
        case idle
        /// A code was sent (or the school reported one is already on its way).
        case sent
    }

    let id: UUID
    let client: WUSTLoginClient
    private(set) var source: Source
    var automaticRecoveryFailure: AutomaticReAuthFailure?
    /// Login account (student ID), used so the Passwords app suggests the credential that
    /// belongs to this user rather than any entry for the school's site.
    let account: String?
    private(set) var challenge: AuthServerReAuthChallenge
    /// Whether a confirmed OTP secret exists in this device's Keychain for this account.
    private(set) var hasLocalToken = false
    private(set) var issuer: String?
    private(set) var accountLabel: String?
    private(set) var stage: Stage = .verify
    private(set) var method: Method
    private(set) var isBusy = false
    private(set) var error: LocalizedStringKey?
    /// Masked destination shown next to the send button, per method.
    private(set) var destinationHint: String?
    /// Per-method send state and cooldown, so an SMS cooldown never blocks WeCom.
    private(set) var codeReadiness: [Method: CodeReadiness] = [:]
    private(set) var cooldowns: [Method: Int] = [:]
    /// Masked phone / e-mail the school would use to verify an OTP re-binding.
    private(set) var bindingOptions: BindingOptions?
    private(set) var bindingChannel: AuthServerReAuthService.OTPVerificationChannel = .phone
    /// Binding-code cooldown, independent from the verification-code cooldowns.
    private(set) var bindingCooldown = 0
    /// The QR image the school issued, held in memory for the user to scan. Not persisted.
    private(set) var bindingQRCode: Data?
    /// Label of an imported token awaiting confirmation; the secret itself stays in the client.
    private(set) var importedTokenLabel: String?
    /// Whether the school-side method is currently OTP (required before any OTP submission).
    private(set) var otpSelected = false
    private(set) var didVerify = false
    /// True once the model is terminal (verified or cancelled) and must ignore further input.
    private(set) var isActive = true

    private let logger = Logger(subsystem: "top.listfx.FiveEggs", category: "Login")
    private let requestID = LoginDiagnostics.requestID
    private let onVerified: () -> Void
    private let onCancelled: () -> Void
    @ObservationIgnored private var countdown: Task<Void, Never>?
    @ObservationIgnored private var task: Task<Void, any Error>?

    init(id: UUID = UUID(), client: WUSTLoginClient, challenge: AuthServerReAuthChallenge, source: Source,
         account: String? = nil,
         onVerified: @escaping () -> Void, onCancelled: @escaping () -> Void) {
        self.id = id
        self.client = client
        self.challenge = challenge
        self.source = source
        self.account = account?.isEmpty == true ? nil : account
        self.method = source == .settings ? .otp : Method(challenge.currentMethod)
        if source == .settings { self.stage = .bindToken }
        self.otpSelected = challenge.currentMethod == .otp
        self.onVerified = onVerified
        self.onCancelled = onCancelled
    }

    /// Reuse a pending account challenge when the user enters token setup.
    func prepareTokenSetup() throws {
        guard isActive, !isBusy else { throw WUSTLoginClientError.operationInProgress }
        guard challenge.availableMethods.contains(.otp) else { throw AuthServerReAuthError.methodUnavailable(.otp) }
        source = .settings
        method = .otp
        stage = .bindToken
    }

    // MARK: - Start

    /// Reads local token state, chooses the preferred method (OTP → SMS → WeCom) and loads the
    /// OTP binding channels when the school offers OTP. Idempotent; safe to call from `.task`.
    func start() async {
        guard isActive, !isBusy else { return }
        await refreshLocalToken()
        await refreshChallenge()
        if challenge.availableMethods.contains(.otp), await client.pendingOTPBinding == nil {
            await perform("读取令牌选项") { _ = try await self.client.selectOTPMethod() }
            await refreshChallenge()
        }
        guard isActive else { return }
        method = source == .settings ? .otp : preferredMethod
        await refreshBindingOptions()
        destinationHint = challenge.accountHint
    }

    /// Prefers OTP, then SMS, then Enterprise WeChat, limited to what the school offers.
    private var preferredMethod: Method {
        for candidate in [Method.otp, .sms, .weCom] where challenge.availableMethods.contains(candidate.reAuth) {
            return candidate
        }
        return .sms
    }

    var availableMethods: [Method] {
        [Method.otp, .sms, .weCom].filter { challenge.availableMethods.contains($0.reAuth) }
    }

    // MARK: - State refresh

    func refreshLocalToken() async {
        let status: WUSTLoginClient.OTPStatus
        do { status = try await client.checkedOTPStatus() }
        catch {
            hasLocalToken = false
            issuer = nil
            accountLabel = nil
            self.error = LocalizedStringKey(WUSTOperation.login.failure(for: error).localizedDescription)
            return
        }
        switch status {
        case .configured(let issuer, let label):
            hasLocalToken = true
            self.issuer = issuer
            accountLabel = label
        case .notConfigured:
            hasLocalToken = false
            issuer = nil
            accountLabel = nil
        }
    }

    private func refreshChallenge() async {
        if let pending = await client.pendingReAuthChallenge {
            challenge = pending
            otpSelected = pending.currentMethod == .otp
        }
    }

    private func refreshBindingOptions() async {
        guard let options = await client.otpBindingOptions() else { bindingOptions = nil; return }
        bindingOptions = BindingOptions(options)
        if VerificationPreference.current == .email, options.emailAvailable { bindingChannel = .email }
        else if options.phoneAvailable { bindingChannel = .phone }
        else if options.emailAvailable { bindingChannel = .email }
    }

    // MARK: - Method switching

    /// Switches the sheet to `method`. SMS / WeCom only change what is shown: the school's
    /// method is switched by the *send* request, so nothing is sent without the user asking.
    func select(_ method: Method) {
        guard isActive, !isBusy, method != self.method else { return }
        guard challenge.availableMethods.contains(method.reAuth) else {
            error = "学校未向该账号开放该验证方式，请换一种方式。"
            return
        }
        self.method = method
        error = nil
        if method == .otp {
            Task {
                await prepareOTP()
                await refreshBindingOptions()
            }
        }
    }

    /// Ensures the school-side method is OTP before any OTP submission.
    private func prepareOTP() async {
        guard isActive, !isBusy else { return }
        if await client.pendingReAuthChallenge?.currentMethod == .otp {
            otpSelected = true
            await refreshChallenge()
            return
        }
        await perform("切换到安全令牌") { _ = try await self.client.selectOTPMethod() }
        await refreshChallenge()
        otpSelected = (await client.pendingReAuthChallenge?.currentMethod == .otp) && error == nil
    }

    // MARK: - Code entry

    func readiness(for method: Method) -> CodeReadiness { codeReadiness[method] ?? .idle }

    func cooldown(for method: Method) -> Int { cooldowns[method] ?? 0 }

    /// Submits the six digits for the method currently shown. SMS / WeCom codes are only
    /// accepted after that method's send was confirmed, so a code is never posted elsewhere.
    func verify(code: String) async {
        guard isActive, !isBusy else { return }
        let code = Self.digits(code)
        guard code.count == 6 else { error = "请输入 6 位验证码。"; return }
        switch method {
        case .otp:
            // A code typed from an external authenticator needs no stored secret and nothing
            // is persisted: the school validates the six digits on the OTP method.
            await perform("安全令牌验证") {
                try await self.ensureOTPSelected()
                guard let pending = await self.client.pendingCodeChallenge else { throw WUSTLoginClientError.staleVerification }
                _ = try await self.client.submitCode(code, method: self.method.reAuth, for: pending)
            } success: { self.didVerify = true }
        case .sms, .weCom:
            guard readiness(for: method) == .sent else {
                error = "请先获取验证码，再输入。"
                return
            }
            await perform("二次验证码验证") {
                guard let pending = await self.client.pendingCodeChallenge else { throw WUSTLoginClientError.staleVerification }
                _ = try await self.client.submitCode(code, method: self.method.reAuth, for: pending)
            } success: { self.didVerify = true }
        }
    }

    /// Verifies with the confirmed token in this device's Keychain. No code is sent anywhere.
    func verifyWithLocalToken() async {
        guard isActive, !isBusy else { return }
        await perform("本机令牌验证") {
            try await self.ensureOTPSelected()
            guard (try await self.client.submitReAuthOTPCode()).isSignedIn else {
                throw WUSTLoginClientError.notAuthenticated
            }
        } success: { self.didVerify = true }
    }

    /// Switches the school's method to OTP and confirms it took effect before an OTP submission.
    private func ensureOTPSelected() async throws {
        if await client.pendingReAuthChallenge?.currentMethod == .otp {
            otpSelected = true
            return
        }
        _ = try await client.selectOTPMethod()
        let selected = await client.pendingReAuthChallenge?.currentMethod == .otp
        otpSelected = selected
        await refreshChallenge()
        guard selected else { throw AuthServerReAuthError.unexpectedMethod(challenge.currentMethod) }
    }

    func sendCode() async {
        guard isActive, !isBusy, method != .otp, cooldown(for: method) == 0 else { return }
        let target = method
        error = nil
        await perform("发送验证码", sendFailure: "学校未确认发送验证码，请稍后重试。") {
            // The send request itself switches the school's method to the one shown.
            guard let pending = await self.client.pendingCodeChallenge else { throw WUSTLoginClientError.staleVerification }
            let sending = try await self.client.requestCode(target.reAuth, for: pending)
            try Task.checkCancellation()
            await self.refreshChallenge()
            self.applySending(sending, for: target)
        }
    }

    private func applySending(_ sending: AuthServerReAuthSMSSending, for method: Method) {
        codeReadiness[method] = .sent
        switch sending {
        case .sent(let receipt):
            startCooldown(receipt.resendAfterSeconds ?? 120, for: method)
            destinationHint = receipt.maskedMobile ?? destinationHint
        case .cooldown(let seconds):
            // The school refused a second send; a code is already on its way.
            startCooldown(seconds ?? 60, for: method)
        }
    }

    // MARK: - OTP binding / recovery

    /// Entry point for binding or recovering a token. Not gated on the school's binding state,
    /// which is not reliably exposed; it only requires the school to offer OTP at all.
    func beginBinding() {
        guard isActive, !isBusy else { return }
        guard challenge.availableMethods.contains(.otp) else {
            error = "学校未向该账号开放安全令牌验证方式。"
            return
        }
        Task {
            await prepareOTP()
            await refreshBindingOptions()
            guard isActive, bindingOptions != nil else {
                if error == nil { error = "学校暂时无法读取令牌绑定选项，请稍后重试。" }
                return
            }
            method = .otp
            stage = .bindToken
            error = nil
        }
    }

    func selectBindingChannel(_ channel: AuthServerReAuthService.OTPVerificationChannel) {
        guard isActive, !isBusy else { return }
        bindingChannel = channel
        error = nil
    }

    func sendBindingCode() async {
        guard isActive, !isBusy, bindingOptions != nil, bindingCooldown == 0 else { return }
        let channel = bindingChannel
        await perform("发送绑定验证码", sendFailure: "暂时无法确认发送状态。若已收到验证码，请输入后继续。") {
            let receipt = try await self.client.sendOTPBindingCode(channel: channel)
            try Task.checkCancellation()
            self.startCooldown(receipt.resendAfterSeconds ?? 120, binding: true)
        }
    }

    /// Step 2: validates the binding code and shows the QR the school issues. The secret is
    /// decoded and kept in the client's memory only; nothing is stored yet.
    func fetchBindingQRCode(code: String) async {
        guard isActive, !isBusy, bindingOptions != nil else { return }
        let code = Self.digits(code)
        guard !code.isEmpty else { error = "请输入收到的绑定验证码。"; return }
        let channel = bindingChannel
        await perform("获取绑定二维码") {
            // WF returns the raw JPEG bytes of the QR (`data:` header and base64 already removed).
            let image = try await self.client.fetchOTPBindingQRCode(code: code, channel: channel)
            try Task.checkCancellation()
            let secret = try await self.client.importOTP(.qrImage(image))
            self.candidate = secret
            self.bindingQRCode = image
            self.importedTokenLabel = String(localized: "学校安全令牌")
            self.error = nil
        }
    }

    /// Imports a token the user already has (pasted `otpauth://` link or a QR image). Memory only
    /// until `confirmImportedToken(code:)` succeeds locally and at the school.
    func importExistingToken(_ source: WUSTLoginClient.OTPImportSource) async {
        guard isActive, !isBusy else { return }
        await perform("导入令牌") {
            let secret = try await self.client.importOTP(source)
            try Task.checkCancellation()
            self.candidate = secret
            self.bindingQRCode = nil
            self.importedTokenLabel = secret.issuer ?? secret.accountLabel ?? String(localized: "已导入令牌")
            self.stage = .bindToken
        }
    }

    func clearBindingQRCode() {
        bindingQRCode = nil
    }

    /// Confirms an imported token with the six digits the authenticator shows now. Verified
    /// locally (±1 step on the server-corrected clock) and then at the school; only when the
    /// school accepts is the secret persisted by WUSTFoundation. Login continues on success.
    func confirmImportedToken(code: String) async {
        guard isActive, !isBusy else { return }
        guard importedTokenLabel != nil else {
            // WF still holds no candidate for this challenge; refuse rather than confirm nothing.
            error = "请先获取或导入令牌。"
            return
        }
        let code = Self.digits(code)
        guard code.count == 6 else { error = "请输入 6 位动态口令。"; return }
        await perform("确认令牌") {
            try await self.ensureOTPSelected()
            guard (try await self.client.confirmOTPImport(code: code)).isSignedIn else {
                throw WUSTLoginClientError.notAuthenticated
            }
        } success: {
            self.didVerify = true
            self.bindingQRCode = nil
            self.importedTokenLabel = nil
        }
    }

    /// Removes the device's confirmed token. Only on the user's explicit request.
    func deleteLocalToken() async {
        guard isActive, !isBusy else { return }
        await perform("删除本机令牌") { try await self.client.deleteOTPSecret() }
        await refreshLocalToken()
    }

    /// Forgets a pending QR / imported token and returns to the method list.
    ///
    /// WF keeps the imported candidate inside the client's challenge and offers no API to drop it
    /// alone. To make sure a discarded import can never be confirmed later, the only allowed way
    /// out of the binding stage after an import is to restart the challenge: the client's
    /// challenge is cancelled so a new one is required. `confirmImportedToken` additionally
    /// refuses when this model holds no import.
    func discardImportedToken() async {
        guard isActive, !isBusy else { return }
        let hadCandidate = importedCandidateExists
        bindingQRCode = nil
        importedTokenLabel = nil
        candidate = nil
        error = nil
        if hadCandidate {
            // Nothing stored yet: discarding only abandons the challenge, the Keychain is untouched.
            finish()
            await client.cancelReAuthLogin()
            onCancelled()
        } else {
            stage = source == .settings ? .bindToken : .verify
        }
    }

    /// Back to the method list before any token was read; nothing to discard yet.
    func backToMethods() {
        guard isActive, !isBusy, importedTokenLabel == nil, bindingQRCode == nil else { return }
        stage = .verify
        error = nil
    }

    private var importedCandidateExists: Bool { importedTokenLabel != nil || bindingQRCode != nil }

    /// Link that opens the system Passwords app with the pending token prefilled, so the user
    /// can save it on this device without scanning the QR. Nil once the flow is terminal or
    /// no candidate has been read yet.
    ///
    /// The candidate lives in memory only (like the client's own copy); the URI is built on
    /// demand and never stored or logged.
    var passwordAppURL: URL? {
        guard isActive, let candidate else { return nil }
        return OTPAuthURI.applePasswords(candidate, account: account ?? candidate.accountLabel ?? "")
    }

    /// The pending token (from the school's QR or an import), in memory until the flow ends.
    @ObservationIgnored private var candidate: OTPSecret?

    // MARK: - Completion

    /// Cancels the challenge. The client discards it so a late result cannot resume the login.
    func cancel() {
        guard isActive else { return }
        finish()
        Task { await client.cancelReAuthLogin() }
        onCancelled()
    }

    /// Marks the model terminal from the outside (session closing / account switch). The client
    /// is cancelled too so an in-flight request can neither continue nor persist a token.
    func terminate() async {
        guard isActive else { return }
        finish()
        await client.cancelReAuthLogin()
    }

    /// Marks the model terminal without awaiting the client; the caller cancels the client.
    func terminateNow() { finish() }

    private func finish() {
        isActive = false
        task?.cancel()
        countdown?.cancel()
        countdown = nil
        isBusy = false
        bindingQRCode = nil
        importedTokenLabel = nil
        candidate = nil
    }

    // MARK: - Gated execution

    /// Runs one step on the client. A verified result completes the flow; `OTPVerificationError`
    /// keeps the challenge alive so the user can retry or switch method.
    private func perform(_ operation: String, sendFailure: LocalizedStringKey? = nil,
                         _ body: @escaping () async throws -> Void,
                         success: (() -> Void)? = nil) async {
        guard isActive, !isBusy else { return }
        isBusy = true
        error = nil
        let started = Task {
            try await LoginDiagnostics.$requestID.withValue(requestID ?? LoginDiagnostics.requestID) {
                try await AppDebug.measure("verification.\(operation)", body)
            }
        }
        task = started
        defer {
            // Only this step owns the slot; `finish()` cancels whatever it holds.
            task = nil
            if isActive { isBusy = false }
        }
        do {
            try await started.value
        } catch is CancellationError {
            return
        } catch {
            guard isActive else { return }
            report(error, operation: operation, sendFailure: sendFailure)
            return
        }
        guard isActive else { return }
        success?()
        guard isActive else { return }
        await refreshLocalToken()
        if didVerify {
            finish()
            onVerified()
        }
    }

    private func startCooldown(_ seconds: Int, for method: Method? = nil, binding: Bool = false) {
        let seconds = max(seconds, 0)
        if binding { bindingCooldown = seconds } else if let method { cooldowns[method] = seconds }
        countdown?.cancel()
        countdown = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, bindingCooldown > 0 || cooldowns.values.contains(where: { $0 > 0 }) else { return }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                if bindingCooldown > 0 { bindingCooldown -= 1 }
                for key in cooldowns.keys where cooldowns[key, default: 0] > 0 {
                    cooldowns[key, default: 0] -= 1
                }
            }
        }
    }

    nonisolated static func digits(_ text: String) -> String {
        String(text.filter { "0123456789".contains($0) }.prefix(6))
    }

    func reportImageFailure() {
        guard isActive else { return }
        error = "无法读取这张图片。"
    }

    private func report(_ error: Error, operation: String, sendFailure: LocalizedStringKey? = nil) {
        #if DEBUG
        LoginDiagnostics.record("\(operation) failed \(LoginDiagnostics.failure(error))")
        #endif
        let errorType = String(reflecting: type(of: error))
        let code = (error as NSError).code
        logger.error("\(operation, privacy: .public)失败，类型 \(errorType, privacy: .public)，错误码 \(code, privacy: .public)")
        switch error {
        case let failure as WUSTFailure:
            self.error = LocalizedStringKey(campusErrorMessage(failure))
        case AuthServerReAuthError.rejected(.invalidCode), AuthServerReAuthError.rejected(.other):
            self.error = sendFailure ?? "验证码错误，请重新输入。"
        case AuthServerReAuthError.rejected(.unauthorized), AuthServerReAuthError.challengeExpired:
            self.error = "本次二次验证已失效，请重新登录。"
        case AuthServerReAuthError.methodUnavailable:
            self.error = "学校未向该账号开放该验证方式。"
        case AuthServerReAuthError.smsNotSent, AuthServerReAuthError.unexpectedMethod, AuthServerReAuthError.methodNotSupported:
            self.error = "学校未确认发送验证码，请稍后重试。"
        case AuthServerLoginError.gatewayVerificationRequired:
            self.error = "学校要求完成 aTrust 验证，请使用官方网页登录。"
        case let error as WUSTLoginClient.OTPVerificationError:
            self.error = Self.message(for: error, fallback: "动态口令未通过，请重试或改用短信。")
        case WUSTLoginClient.OTPConfirmationError.unsupportedDigits(let digits):
            self.error = "学校只接受 6 位动态口令，该令牌为 \(digits) 位，无法导入。"
        case let error as WUSTLoginClient.OTPConfirmationError:
            self.error = Self.message(for: error, fallback: "输入的动态口令与令牌不一致。")
        case let error as AuthServerReAuthService.OTPBindingError:
            self.error = sendFailure ?? Self.message(for: error, fallback: "绑定验证码错误或已过期。")
        case let error as OTPImportError:
            self.error = Self.message(for: error, fallback: "无法识别该令牌链接。")
        case let error as OTPQRCodeError:
            self.error = Self.message(for: error, fallback: "无法读取二维码。")
        case WUSTLoginClientError.verificationNotPending:
            self.error = "本次二次验证已失效，请重新登录。"
        case WUSTLoginClientError.notAuthenticated, AuthServerLoginError.loginNotCompleted:
            self.error = sendFailure ?? "学校认证未完成，请重新登录。"
        case WUSTLoginClientError.staleVerification, WUSTLoginClientError.verificationMethodMismatch,
             AuthServerLoginError.responseFailure:
            self.error = LocalizedStringKey(campusErrorMessage(error))
        case let error as WUSTNetworkError:
            self.error = Self.message(for: error, fallback: "无法连接学校服务，请稍后重试。")
        case let networkError as URLError:
            self.error = networkError.code == .timedOut ? "连接学校服务超时，请重试。" : "无法连接学校服务，请检查网络后重试。"
        default:
            self.error = sendFailure ?? "二次验证失败，请重试。"
        }
    }

    nonisolated private static func message(for error: LocalizedError, fallback: LocalizedStringKey) -> LocalizedStringKey {
        error.errorDescription.map { LocalizedStringKey($0) } ?? fallback
    }
}
