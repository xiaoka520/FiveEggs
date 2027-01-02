import LocalAuthentication
import SwiftUI
import WUSTFoundation

struct OTPActionPrompt: DynamicProperty {
    let account: String?
    @Environment(ReviewDemoState.self) private var review: ReviewDemoState?

    private var synced: Bool {
        guard let account else { return review?.cloudOTP ?? true }
        return CampusOTPSecretStore.syncEnabled(for: account)
    }

    @State private var context: LAContext?
    static let failure: LocalizedStringKey = "身份验证未通过，令牌未删除。"

    func cancel() {
        context?.invalidate()
        context = nil
    }

    func authorizeDeletion() async throws -> Bool {
        try await authorize(reason: synced
            ? String(localized: "验证身份以从所有同步设备删除安全令牌")
            : String(localized: "验证身份以删除本机安全令牌"))
    }

    func authorize(reason: String) async throws -> Bool {
        guard context == nil else { return false }
        let request = LAContext()
        context = request
        defer {
            request.invalidate()
            if context === request { context = nil }
        }
        request.localizedFallbackTitle = ""
        do {
            let approved = try await request.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
            return approved && context === request && !Task.isCancelled
        } catch {
            guard context === request, !Task.isCancelled else { return false }
            switch (error as? LAError)?.code {
            case .userCancel, .systemCancel, .appCancel: return false
            default: throw error
            }
        }
    }

    var action: LocalizedStringKey { synced ? "从所有设备删除" : "删除本机令牌" }
    var title: LocalizedStringKey { synced ? "从所有设备删除令牌？" : "删除本机令牌？" }
    var message: LocalizedStringKey {
        synced
            ? "已开启 iCloud 钥匙串同步。此令牌会从所有同步设备上删除，学校绑定不受影响。"
            : "仅删除本机令牌，学校绑定不受影响。"
    }
}

struct OTPViewer: View {
    enum Source {
        case school(String)
        case review
    }

    let source: Source
    var delete: (() async throws -> Void)?

    @Environment(\.scenePhase) private var phase
    @State private var authentication: LAContext?
    @State private var authorized = false
    @State private var reading: OTPReading?
    @State private var symbol = "person.badge.key"
    @State private var issue: LocalizedStringKey?
    private var tokenPrompt: OTPActionPrompt

    init(source: Source, delete: (() async throws -> Void)? = nil) {
        self.source = source
        self.delete = delete
        switch source {
        case .school(let account): tokenPrompt = OTPActionPrompt(account: account)
        case .review: tokenPrompt = OTPActionPrompt(account: nil)
        }
    }
    @State private var copyingURL = false
    @State private var copiedURL = false
    @State private var confirmingDeletion = false

    private var active: Bool { phase == .active && authorized && authentication == nil }

    private var presentation: TokenPresentation {
        switch source {
        case .school:
            // Face ID can finish just before a time step changes while the scene is inactive.
            let code = active && reading?.remaining(at: Date()) != nil ? reading?.code : nil
            return TokenPresentation(
                code: code,
                period: reading?.period ?? 1, expiresAt: reading?.expiresAt,
                authenticating: authentication != nil || (authorized && code == nil), symbol: symbol
            )
        case .review:
            return TokenPresentation(
                code: active ? ReviewDemoState.verificationCode : nil,
                period: 1, expiresAt: nil, authenticating: authentication != nil, symbol: symbol, isDemo: true
            )
        }
    }

    var body: some View {
        EggTokenFace(token: presentation, action: toggle)
            .onAppear { symbol = LoginBiometrics.symbol }
            .task(id: authentication) {
                if let authentication { await authenticate(authentication) }
            }
            .task(id: active) {
                if active, case .school(let id) = source { await refreshCodes(for: id) }
            }
            .onChange(of: phase) { _, newPhase in
                // The biometric prompt itself can temporarily deactivate the scene.
                if newPhase == .background { tokenPrompt.cancel(); copyingURL = false }
                if newPhase == .background || (newPhase == .inactive && authorized) { lock() }
            }
            .onDisappear { lock(); tokenPrompt.cancel(); copyingURL = false }
            .task(id: copyingURL) {
                guard copyingURL, case .school(let account) = source else { return }
                defer { copyingURL = false }
                do {
                    guard try await tokenPrompt.authorize(reason: String(localized: "设置 URL 包含令牌密钥。验证身份以拷贝到本机。")) else { return }
                } catch {
                    issue = "生物识别未通过，未拷贝设置 URL。"
                    return
                }
                do {
                    let secret = try await OTPReading.secret(for: account)
                    guard !Task.isCancelled, copyingURL, phase != .background else { return }
                    guard let url = OTPAuthURI.standard(secret),
                          OTPClipboard.shared.copy(url, expiresAt: nil) else {
                        issue = "无法拷贝设置 URL。"
                        return
                    }
                    copiedURL = true
                } catch {
                    if !Task.isCancelled { issue = "无法拷贝设置 URL。" }
                }
            }
            .alert("已拷贝设置 URL", isPresented: $copiedURL) {} message: {
                Text("请仅粘贴到可信的验证器中。")
            }
            .toolbar {
                if delete != nil {
                    Menu {
                        if case .school = source {
                            Button("拷贝设置 URL", systemImage: "doc.on.doc") {
                                lock()
                                copyingURL = true
                            }
                        }
                        Button(tokenPrompt.action, systemImage: "trash", role: .destructive) {
                            lock()
                            confirmingDeletion = true
                        }
                    } label: {
                        Label("更多", systemImage: "ellipsis")
                    }
                }
            }
            .alert(tokenPrompt.title, isPresented: $confirmingDeletion) {
                Button("删除", role: .destructive) {
                    Task {
                        do {
                            guard try await tokenPrompt.authorizeDeletion() else { return }
                        } catch {
                            issue = OTPActionPrompt.failure
                            return
                        }
                        do { try await delete?() }
                        catch { issue = "暂时无法删除安全令牌，请重试。" }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text(tokenPrompt.message)
            }
            .alert("安全令牌暂不可用", isPresented: Binding(
                get: { issue != nil }, set: { if !$0 { issue = nil } }
            )) {} message: {
                if let issue { Text(issue) }
            }
    }

    private func lock() {
        authentication?.invalidate()
        authentication = nil
        authorized = false
        reading = nil
    }

    private func toggle() {
        if authorized { lock(); return }
        guard phase == .active, authentication == nil else { return }
        let context = LAContext()
        context.localizedFallbackTitle = ""
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else {
            issue = "生物识别暂不可用，无法显示验证码。"
            return
        }
        authentication = context
    }

    private func authenticate(_ context: LAContext) async {
        defer {
            context.invalidate()
            if authentication === context { authentication = nil }
        }
        do {
            let first = try await verifyAndStartReading(context)
            guard !Task.isCancelled, authentication === context, phase != .background else {
                first?.cancel()
                return
            }
            authorized = true
            AppDebug.log("token.authenticated")
            if let first {
                await readCode { try await first.value }
            }
        } catch {
            guard !Task.isCancelled, authentication === context else { return }
            AppDebug.log("token.authenticationFailed type=\(type(of: error)) code=\((error as NSError).code)")
            switch (error as? LAError)?.code {
            case .userCancel, .systemCancel, .appCancel: break
            default: issue = "生物识别未通过，请重试。"
            }
        }
    }

    // Start on the successful Face ID callback, without waiting for foreground
    // work on the main actor. Only the current authentication may publish it.
    private func verifyAndStartReading(_ context: LAContext) async throws -> Task<OTPReading, Error>? {
        let source = source
        return try await withCheckedThrowingContinuation { continuation in
            context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: String(localized: "验证身份以查看安全令牌验证码")
            ) { @Sendable success, error in
                guard success else {
                    continuation.resume(throwing: error ?? LAError(.authenticationFailed))
                    return
                }
                switch source {
                case .school(let id):
                    let first = Task.detached(priority: .userInitiated) {
                        try Task.checkCancellation()
                        return try await OTPReading.current(for: id)
                    }
                    continuation.resume(returning: first)
                case .review:
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func readCode(_ load: () async throws -> OTPReading) async {
        let context = authentication
        do {
            let next = try await load()
            guard !Task.isCancelled, authentication === context, authorized, phase != .background else { return }
            reading = next
        } catch {
            guard !Task.isCancelled, authentication === context, authorized else { return }
            lock()
            issue = "无法生成验证码，请检查安全令牌配置。"
        }
    }

    private func refreshCodes(for id: String) async {
        while active && !Task.isCancelled {
            let now = Date()
            if let reading, reading.remaining(at: now) != nil {
                try? await Task.sleep(for: .seconds(reading.expiresAt.timeIntervalSince(now)))
            } else {
                reading = nil
                await readCode { try await OTPReading.current(for: id) }
            }
        }
    }
}

private extension OTPReading {
    @concurrent static func current(for id: String) async throws -> Self {
        try await Self(secret: secret(for: id), at: Date())
    }

    @concurrent static func secret(for id: String) async throws -> OTPSecret {
        try Task.checkCancellation()
        guard let secret = try CampusOTPSecretStore().load(
            account: id, host: WUSTLoginClient.otpHost
        ) else { throw WUSTLoginClient.OTPNotConfiguredError() }
        return secret
    }
}
