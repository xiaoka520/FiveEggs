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
                        TimelineView(.everyMinute) { context in
                            let tasks = entry.tasks.filter { $0.deadline > context.date }
                            if tasks.isEmpty {
                                Text("希冀首页暂无未截止的任务。")
                            } else {
                                LearningTaskSection(title: "首页任务", count: tasks.count) {
                                    ForEach(tasks) { task in
                                        LearningTaskCard(course: task.category, symbol: symbol(task.kind),
                                                         title: task.title, kind: nil, deadline: task.deadline,
                                                         startsAt: task.startTime, upcoming: task.startTime > context.date)
                                    }
                                }
                            }
                        }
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

    private var loginName: String { account.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var ready: Bool { !loginName.isEmpty && !password.isEmpty && request == nil }

    var body: some View {
        LearningSignInCard(title: "希冀", busy: request != nil) {
            LearningCredentials(
                accountLabel: "希冀账号（学号）",
                detail: "启用学习平台账密同步后，已保存的续登密码会通过 iCloud 钥匙串同步。",
                account: $account, password: $password,
                automaticLogin: $automaticLogin, submit: submit
            )
            LearningSignInButton(issue: issue, ready: ready, busy: request != nil, action: submit)
        }
        .onDisappear {
            request?.cancel()
            request = nil
            password = ""
        }
    }

    private func submit() {
        guard ready else { return }
        issue = nil
        request = Task { [loginName, password] in
            defer { if !Task.isCancelled { request = nil } }
            let maxAttempts = 3
            for attempt in 1...maxAttempts {
                do {
                    LearningLoginRetry.log("educg", "manualRequestStarted")
                    let client = try await EducgSession.authenticate(account: loginName, password: password)
                    session.signIn(client, renewalPassword: automaticLogin ? password : nil)
                    return
                } catch {
                    LearningLoginRetry.log("educg", "manualRequestFailed", error: error)
                    guard !Task.isCancelled else { return }
                    switch error {
                    case is EducgCaptchaRecognitionError, EducgLoginError.expired:
                        if attempt < maxAttempts { continue }
                        issue = String(localized: "希冀自动验证失败，请重试。")
                    case EducgLoginError.rejected:
                        // The server also uses this response for incorrect credentials.
                        issue = String(localized: "希冀登录未通过，请核对账号和密码后重试。")
                    case is EducgLoginError:
                        issue = String(localized: "希冀自动验证失败，请重试。")
                    default:
                        issue = error.localizedDescription
                    }
                    return
                }
            }
        }
    }
}
