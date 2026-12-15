import SwiftUI
import WUSTFoundation

struct WeLearnTool: View {
    let session: WeLearnSession
    @State private var confirmLogout = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if session.storageFailure {
                    Label("无法更新本机的 WE Learn 登录信息。", systemImage: "exclamationmark.triangle")
                }
                if session.needsLogin {
                    if session.expired { Text("WE Learn 登录已失效，请重新登录。").foregroundStyle(.secondary) }
                    WeLearnSignIn(session: session)
                } else if session.client == nil {
                    if session.failed {
                        Text("无法恢复 WE Learn 登录，请重试。")
                        Button("重试") { session.refresh() }
                        Button("退出 WE Learn", role: .destructive) { confirmLogout = true }
                    } else {
                        ProgressView()
                    }
                } else {
                    pending
                }
            }
            .frame(maxWidth: 720)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .academicPage()
        .navigationTitle("WE Learn")
        .onAppear { session.refresh() }
        .toolbar {
            if session.client != nil {
                LearningRefreshButton(loading: session.loading) { session.refresh() }
                Menu {
                    Button("退出 WE Learn", role: .destructive) { confirmLogout = true }
                } label: { Label("更多", systemImage: "ellipsis.circle") }
            }
        }
        .confirmationDialog("退出 WE Learn？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("退出 WE Learn", role: .destructive) { session.signOut() }
        } message: {
            Text("开启同步时，也会移除同步的 WE Learn 会话和账密。")
        }
    }

    @ViewBuilder private var pending: some View {
        if session.failed {
            VStack(alignment: .leading, spacing: 8) {
                Label("WE Learn 任务加载失败", systemImage: "exclamationmark.triangle")
                if session.tasks?.isEmpty == false { Text("下方为上次读取的结果。").font(.footnote) }
                Button("重试") { session.refresh() }.buttonStyle(.bordered)
            }.academicCard()
        }
        if let rows = session.tasks, !rows.isEmpty {
            LearningTaskSection(title: "未完成", count: rows.count) {
                ForEach(rows) { row in
                    LearningTaskCard(
                        course: row.courseName, symbol: "book.pages", title: row.title,
                        kind: row.kind.isEmpty ? nil : Text(row.kind), deadline: row.deadline
                    )
                }
            }
            Text("时间均为北京时间。").font(.footnote).foregroundStyle(.secondary)
        } else if session.tasks != nil && !session.loading && !session.failed {
            ContentUnavailableView("暂无待办任务", systemImage: "checkmark.circle")
        }
    }
}

private struct WeLearnSignIn: View {
    let session: WeLearnSession
    @State private var account = ""
    @State private var password = ""
    @State private var code = ""
    @State private var client: WeLearnClient?
    @State private var step: WeLearnLoginStep?
    @State private var captcha: Image?
    @State private var sent = false
    @State private var issue: String?
    @State private var request: Task<Void, Never>?
    @State private var appleID: UUID?
    @State private var appleFailed = false

    private var loginName: String { account.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var ready: Bool {
        if step == .smsRequired { return sent && !code.isEmpty }
        guard !loginName.isEmpty, password.utf16.count >= 6 else { return false }
        return step == nil || (captcha != nil && code.count == 4)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("WE Learn", systemImage: "book.pages.fill").font(.title2.bold())
            Text("使用外教社独立账号登录。开启学习平台同步后，账号和密码会存入 iCloud 钥匙串。")
                .font(.footnote).foregroundStyle(.secondary)
            if step != .smsRequired {
                TextField("外教社邮箱或手机号", text: $account)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .disabled(step != nil)
                SecureField("外教社密码", text: $password)
            }
            if step == .imageRequired {
                HStack {
                    if let captcha { captcha.resizable().scaledToFit().frame(maxWidth: 140, maxHeight: 54) }
                    Button("更换验证码") { run { try await loadImage() } }
                }
                TextField("四位图形验证码", text: $code).autocorrectionDisabled()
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
                TextField("短信验证码", text: $code).textContentType(.oneTimeCode)
            }
            if let issue { Text(issue).foregroundStyle(.red).font(.footnote) }
            if request != nil { ProgressView().frame(maxWidth: .infinity) }
            Button { run { try await submit() } } label: {
                Text("登录").frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).disabled(!ready)
            if step == nil {
                Button {
                    appleFailed = false
                    appleID = UUID()
                } label: {
                    Label("通过 Apple 登录", systemImage: "apple.logo").frame(maxWidth: .infinity)
                }.buttonStyle(.bordered)
            } else {
                Button("返回账号登录") { reset() }
            }
        }
        .onAppear {
            if account.isEmpty, password.isEmpty, let saved = session.syncedCredential {
                account = saved.account
                password = saved.password
            }
        }
        .textFieldStyle(.roundedBorder)
        .controlSize(.large)
        .disabled(request != nil)
        .academicCard()
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity)
        .sheet(isPresented: Binding(get: { appleID != nil }, set: { if !$0 { appleID = nil } })) {
            NavigationStack {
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
            do { try await operation() }
            catch {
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
            if step == .imageRequired { issue = String(localized: "请检查密码并输入新的图形验证码。") }
            step = next
            try await loadImage()
        case .smsRequired:
            step = next
            code = ""
            captcha = nil
            sent = false
        case .authenticated:
            session.signIn(active, password: password)
            reset()
        }
    }
}
