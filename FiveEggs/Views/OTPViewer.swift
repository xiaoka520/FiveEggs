import LocalAuthentication
import SwiftUI
import WUSTFoundation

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
                if newPhase == .background || (newPhase == .inactive && authorized) { lock() }
            }
            .onDisappear(perform: lock)
            .toolbar {
                if delete != nil {
                    Menu {
                        Button("删除本机令牌", systemImage: "trash", role: .destructive) {
                            lock()
                            confirmingDeletion = true
                        }
                    } label: {
                        Label("更多", systemImage: "ellipsis")
                    }
                }
            }
            .confirmationDialog("删除本机令牌？", isPresented: $confirmingDeletion, titleVisibility: .visible) {
                Button("删除本机令牌", role: .destructive) {
                    Task {
                        do { try await delete?() }
                        catch { issue = "暂时无法删除安全令牌，请重试。" }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("仅删除本机令牌，学校绑定不受影响。")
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
        guard let secret = try CampusNetworkPreference.otpStore().load(
            account: id, host: WUSTLoginClient.otpHost
        ) else { throw WUSTLoginClient.OTPNotConfiguredError() }
        return try Self(secret: secret, at: Date())
    }
}
