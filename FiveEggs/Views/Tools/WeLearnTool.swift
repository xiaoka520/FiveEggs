import SwiftUI
import WUSTFoundation

struct WeLearnTool: View {
    let session: WeLearnSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if session.storageFailure {
                    Label("无法更新本机的 WE Learn 登录信息。", systemImage: "exclamationmark.triangle")
                }
                if session.client != nil { pending }
            }
            .frame(maxWidth: 720)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .academicPage()
        .navigationTitle("WE Learn")
        .onAppear { session.refreshOnAppear() }
        .toolbar {
            if session.client != nil {
                LearningRefreshButton(loading: session.loading) { session.refresh() }
            }
        }
    }

    @ViewBuilder private var pending: some View {
        if session.failed && session.client != nil {
            VStack(alignment: .leading, spacing: 8) {
                Label("WE Learn 任务加载失败", systemImage: "exclamationmark.triangle")
                if session.tasks?.isEmpty == false { Text("下方为上次读取的结果。").font(.footnote) }
                Button("重试") { session.refresh() }.buttonStyle(.bordered)
            }.academicCard()
        }
        if session.loading && session.tasks == nil { LearningTaskPlaceholder(title: "未完成") }
        if let tasks = session.tasks {
            TimelineView(.explicit([Date.distantPast] + tasks.compactMap(\.deadline).sorted())) { context in
                let now = max(context.date, Date.now)
                let rows = tasks.filter { ($0.deadline ?? .distantFuture) > now }
                if !rows.isEmpty {
                    LearningTaskSection(title: "未完成", count: rows.count) {
                        ForEach(rows) { row in
                            LearningTaskCard(
                                course: row.courseName, symbol: "book.pages", title: row.title,
                                kind: row.kind.isEmpty ? nil : Text(row.kind), deadline: row.deadline
                            )
                        }
                    }
                    Text("时间均为北京时间。").font(.footnote).foregroundStyle(.secondary)
                } else if !session.loading && !session.failed && !session.needsLogin {
                    ContentUnavailableView("暂无待办任务", systemImage: "checkmark.circle")
                }
            }
        }
    }
}

struct WeLearnSignIn: View {
    let session: WeLearnSession
    @State private var account = ""
    @State private var password = ""
    @FocusState private var codeFocused: Bool
    @State private var code = ""
    @State private var client: WeLearnClient?
    @State private var step: WeLearnLoginStep?
    @State private var captcha: Image?
    @State private var sent = false
    @State private var issue: String?
    @State private var request: Task<Void, Never>?
    @State private var appleID: UUID?
    @State private var appleFailed = false
    @State private var automaticLogin = true

    private var loginName: String { account.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var ready: Bool {
        if step == .smsRequired { return sent && !code.isEmpty }
        guard !loginName.isEmpty, password.utf16.count >= 6 else { return false }
        return step == nil || (captcha != nil && code.count == 4)
    }

    var body: some View {
        LearningSignInCard(title: "WE Learn", busy: request != nil) {
            if step != .smsRequired {
                LearningCredentials(
                    accountLabel: "外教社邮箱或手机号",
                    detail: "启用学习平台账密同步后，已保存的续登密码会通过 iCloud 钥匙串同步。",
                    account: $account, password: $password,
                    automaticLogin: $automaticLogin, accountLocked: step != nil
                )
            }
            if step == .imageRequired {
                HStack {
                    if let captcha { captcha.resizable().scaledToFit().frame(maxWidth: 140, maxHeight: 54) }
                    Button("更换验证码") { run { try await loadImage() } }
                }
                LoginInputRow(systemImage: "number", isFocused: codeFocused) {
                    TextField("四位图形验证码", text: $code).autocorrectionDisabled()
                        .focused($codeFocused)
                }
            } else if step == .smsRequired {
                Button(sent ? "重新发送短信验证码" : "发送短信验证码") {
                    run {
                        guard let client else { throw WeLearnLoginError.invalidStep }
                        try await client.sendSMS()
                        try Task.checkCancellation()
                        sent = true
                        code = ""
                    }
                }
                LoginInputRow(systemImage: "number", isFocused: codeFocused) {
                    TextField("短信验证码", text: $code).textContentType(.oneTimeCode)
                        .focused($codeFocused)
                }
            }
            LearningSignInButton(issue: issue, ready: ready, busy: request != nil) { run { try await submit() } }
            if step == nil {
                LearningSignInAlternative(title: "通过 Apple 登录", symbol: "apple.logo") {
                    appleFailed = false
                    appleID = UUID()
                }
            } else {
                LearningSignInAlternative(title: "返回账号登录") { reset() }
            }
        }
        .onAppear {
            if account.isEmpty, password.isEmpty, let saved = session.savedCredential {
                account = saved.account
                password = saved.password
            }
        }
        .sheet(isPresented: Binding(get: { appleID != nil }, set: { if !$0 { appleID = nil } })) {
            ViewportNavigationSheet {
                Group {
                    if appleFailed {
                        ContentUnavailableView {
                            Label("Apple 登录未完成", systemImage: "exclamationmark.triangle")
                        } actions: { Button("重试") { appleID = UUID(); appleFailed = false } }
                    } else if let id = appleID {
                        WeLearnAppleLoginView { result in
                            guard appleID == id else { return }
                            switch result {
                            case .success(let authorized):
                                appleID = nil
                                session.signIn(authorized)
                            case .failure: appleFailed = true
                            }
                        }.id(id)
                    }
                }
                .navigationTitle("通过 Apple 登录")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { appleID = nil }
                    }
                }
            }
            #if os(macOS)
            .frame(minWidth: 520, minHeight: 620)
            #endif
        }
        .onDisappear {
            request?.cancel()
            appleID = nil
            reset()
        }
    }

    private func reset() {
        client = nil
        password = ""
        code = ""
        step = nil
        issue = nil
        captcha = nil
        sent = false
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard request == nil else { return }
        issue = nil
        request = Task {
            defer { request = nil }
            LearningLoginRetry.log("welearn", "manualRequestStarted")
            do { try await operation() }
            catch {
                LearningLoginRetry.log("welearn", "manualRequestFailed", error: error)
                guard !Task.isCancelled else { return }
                issue = (error as? WeLearnLoginError)?.errorDescription ?? String(localized: "WE Learn 请求失败，请重试。")
            }
        }
    }

    private func loadImage() async throws {
        guard let client else { throw WeLearnLoginError.invalidStep }
        captcha = nil
        code = ""
        let data = try await client.loadCaptcha()
        try Task.checkCancellation()
        #if os(macOS)
        guard let image = NSImage(data: data) else { throw WeLearnLoginError.invalidResponse }
        captcha = Image(nsImage: image)
        #else
        guard let image = UIImage(data: data) else { throw WeLearnLoginError.invalidResponse }
        captcha = Image(uiImage: image)
        #endif
    }

    private func submit() async throws {
        let active: WeLearnClient
        if let client, client.account == loginName { active = client }
        else { active = try WeLearnClient(account: loginName); client = active }
        let next: WeLearnLoginStep
        if step == .smsRequired {
            next = try await active.verifySMS(code: code)
        } else {
            if step == .imageRequired { captcha = nil }
            next = try await active.login(password: password, imageCode: step == .imageRequired ? code : nil)
        }
        try Task.checkCancellation()
        switch next {
        case .imageRequired:
            LearningLoginRetry.log("welearn", "imageRequired")
            if step == .imageRequired { issue = String(localized: "请检查密码并输入新的图形验证码。") }
            step = next
            try await loadImage()
        case .smsRequired:
            LearningLoginRetry.log("welearn", "smsRequired")
            step = next
            code = ""
            captcha = nil
            sent = false
        case .authenticated:
            LearningLoginRetry.log("welearn", "authenticated")
            session.signIn(active, password: password, automaticLogin: automaticLogin)
            reset()
        }
    }
}
