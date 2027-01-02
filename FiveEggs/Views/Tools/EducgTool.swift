import SwiftUI
import WUSTFoundation

struct EducgTool: View {
    let session: EducgSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if session.expired {
                    Text(session.failure ?? String(localized: "希冀登录已失效，请重新登录。"))
                } else if session.connected {
                    if let failure = session.failure {
                        Text(failure).foregroundStyle(.secondary)
                    }
                    if let entry = session.entry {
                        EducgTaskList(rows: entry.tasks)
                        Text("时间均为北京时间。希冀首页不显示提交状态。")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if session.loading {
                        LearningTaskPlaceholder(title: "首页任务")
                    }
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .academicPage()
        .navigationTitle("希冀")
        .fiveEggsInlineTitle()
        .toolbar {
            if session.connected {
                LearningRefreshButton(loading: session.loading) {
                    Task { await session.refresh(force: true) }
                }
            }
        }
        .task { await session.refresh() }
    }

}

struct EducgTaskList: View {
    let rows: [EducgTask]

    var body: some View {
        LearningTimeline(dates: rows.flatMap { [$0.startTime, $0.deadline] }) { now in
            let tasks = rows.filter { $0.deadline > now }
            if tasks.isEmpty {
                Text("希冀首页暂无未截止的任务。")
            } else {
                LearningTaskSection(title: "首页任务", count: tasks.count) {
                    ForEach(tasks) { task in
                        LearningTaskCard(course: task.category, symbol: symbol(task.kind),
                                         title: task.title, kind: nil, deadline: task.deadline,
                                         startsAt: task.startTime, upcoming: task.startTime > now)
                    }
                }
            }
        }
    }

    private func symbol(_ kind: EducgTask.Kind) -> String {
        switch kind {
        case .assignment: "pencil.line"
        case .exam: "doc.text"
        case .experiment: "desktopcomputer"
        case .other: "list.bullet"
        }
    }
}

struct EducgSignIn: View {
    let session: EducgSession
    @State private var account = ""
    @State private var password = ""
    @State private var automaticLogin = true
    @State private var issue: String?
    @State private var request: Task<Void, Never>?

    @State private var challenge: EducgLogin?
    @State private var code = ""
    @State private var manual = false
    private var loginName: String { account.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var ready: Bool { !loginName.isEmpty && !password.isEmpty && request == nil && (challenge == nil || !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }

    var body: some View {
        LearningSignInCard(title: "希冀", busy: request != nil) {
            LearningCredentials(
                accountLabel: "希冀账号（学号）",
                detail: "启用学习平台账密同步后，已保存的续登密码会通过 iCloud 钥匙串同步。",
                account: $account, password: $password,
                automaticLogin: $automaticLogin, submit: { submit() }
            )
            if let challenge {
                EducgCodeField(image: challenge.captchaImage, code: $code, refresh: {
                    self.challenge = nil
                    code = ""
                    submit(refreshOnly: true)
                }, submit: { submit() })
            }
            LearningSignInButton(issue: issue, ready: ready, busy: request != nil, action: { submit() })
        }
        .onChange(of: loginName) {
            challenge = nil
            code = ""
            manual = false
            issue = nil
        }
        .onDisappear {
            challenge = nil
            code = ""
            manual = false
            request?.cancel()
            request = nil
            password = ""
        }
    }

    private func submit(refreshOnly: Bool = false) {
        guard ready else { return }
        issue = nil
        request = Task { [loginName, password] in
            defer { if !Task.isCancelled { request = nil } }
            do {
                let current: EducgLogin
                let answer: String
                if let challenge {
                    current = challenge
                    answer = code
                } else {
                    current = try await EducgLogin.prepare(account: loginName)
                    try Task.checkCancellation()
                    guard self.loginName == loginName else { return }
                    if manual && current.requiresCaptcha {
                        challenge = current
                        return
                    }
                    guard !refreshOnly else { return }
                    do {
                        answer = try await EducgSession.suggestedCode(for: current)
                    } catch {
                        guard !Task.isCancelled, current.requiresCaptcha, !campusReadCancelled(error) else { return }
                        manual = true
                        challenge = current
                        return
                    }
                }
                try Task.checkCancellation()
                guard self.loginName == loginName else { return }
                // Each challenge can only be submitted once. A rejection may
                // also mean wrong credentials, so never retry automatically.
                challenge = nil
                code = ""
                let client = try await current.login(password: password, captchaCode: answer)
                try Task.checkCancellation()
                guard self.loginName == loginName else { return }
                session.signIn(client, renewalPassword: automaticLogin ? password : nil)
            } catch {
                guard !Task.isCancelled, !campusReadCancelled(error) else { return }
                let failure = WUSTOperation.educgLogin.failure(for: error)
                if [.credentials, .invalidImage, .captchaRequired, .challengeExpired].contains(failure.code) {
                    manual = true
                    issue = String(localized: "希冀登录未通过，请核对账号和密码后重试。")
                } else { issue = campusErrorMessage(failure) }
            }
        }
    }
}

struct EducgCodeField: View {
    let image: Data
    @Binding var code: String
    let refresh: () -> Void
    let submit: () -> Void
    @FocusState private var focused: Bool

    private var picture: Image? {
        #if os(macOS)
        NSImage(data: image).map { Image(nsImage: $0) }
        #else
        UIImage(data: image).map { Image(uiImage: $0) }
        #endif
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                if let picture {
                    picture.resizable().scaledToFit().frame(maxWidth: 150, maxHeight: 56)
                        .accessibilityLabel("图形验证码")
                }
                Button("更换验证码", action: refresh)
            }
            LoginInputRow(systemImage: "number", isFocused: focused) {
                TextField("图形验证码", text: $code)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .focused($focused)
                    .onSubmit(submit)
                    .accessibilityIdentifier("educg.manualCode")
            }
        }
    }
}
