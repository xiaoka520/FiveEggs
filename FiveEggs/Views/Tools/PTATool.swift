import SwiftUI
import WUSTFoundation

struct PTASignIn: View {
    let session: PTASession
    @State private var official = false
    @State private var requiresVerification = false
    @State private var account = ""
    @State private var password = ""
    @State private var automaticLogin = true
    @State private var issue: String?
    @State private var request: Task<Void, Never>?

    private var loginName: String { account.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var ready: Bool { !loginName.isEmpty && !password.isEmpty && request == nil }

    var body: some View {
        LearningSignInCard(title: "PTA", busy: request != nil) {
            LearningCredentials(
                accountLabel: "PTA 邮箱或手机号",
                detail: "启用学习平台账密同步后，已保存的续登密码会通过 iCloud 钥匙串同步。",
                account: $account, password: $password,
                automaticLogin: $automaticLogin, submit: submit
            )
            if requiresVerification {
                LearningSignInButton(title: "继续官方验证", issue: issue, action: openOfficialLogin)
                LearningSignInAlternative(title: "重试密码登录", action: submit).disabled(!ready)
            } else {
                LearningSignInButton(issue: issue, ready: ready, busy: request != nil, action: submit)
                LearningSignInAlternative(title: "使用 PTA 官方登录", symbol: "safari", action: openOfficialLogin)
            }
            Text("官方登录仅保存会话。").font(.footnote).foregroundStyle(.secondary)
        }
        .navigationDestination(isPresented: $official) {
            PTALoginView { result in
                guard official else { return }
                do {
                    try session.signIn(result.get(), renewalPassword: nil)
                    // The containing sheet closes when the session becomes connected.
                } catch {
                    if !campusReadCancelled(error) {
                        issue = campusErrorMessage(WUSTOperation.ptaLogin.failure(for: error))
                    }
                    official = false
                }
            }
            .safeAreaInset(edge: .top) {
                Text("请在 PTA 官网继续登录。五颗蛋仅保存本次会话。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
            .navigationTitle("PTA")
            .fiveEggsInlineTitle()
        }
        .onDisappear {
            request?.cancel()
            request = nil
            password = ""
        }
    }

    private func openOfficialLogin() {
        issue = nil
        password = ""
        official = true
    }

    private func submit() {
        guard ready else { return }
        requiresVerification = false
        issue = nil
        request = Task { [loginName, password] in
            defer { if !Task.isCancelled { request = nil } }
            do {
                LearningLoginRetry.log("pta", "manualRequestStarted")
                let client = try await PTAClient.login(account: loginName, password: password, automaticallyVerifyCaptcha: true)
                try Task.checkCancellation()
                try session.signIn(client, renewalPassword: automaticLogin ? password : nil)
            } catch where WUSTOperation.ptaLogin.failure(for: error).code == .captchaRequired {
                LearningLoginRetry.log("pta", "captchaRequired")
                guard !Task.isCancelled else { return }
                requiresVerification = true
                issue = String(localized: "PTA 自动验证未完成，请重试或使用官方登录。")
            } catch where WUSTOperation.ptaLogin.failure(for: error).code == .gateway {
                LearningLoginRetry.log("pta", "mfaRequired")
                guard !Task.isCancelled else { return }
                requiresVerification = true
                issue = String(localized: "PTA 要求多因素身份验证。请在官方页面完成登录。")
            } catch {
                LearningLoginRetry.log("pta", "manualRequestFailed", error: error)
                if !Task.isCancelled, !campusReadCancelled(error) {
                    issue = campusErrorMessage(WUSTOperation.ptaLogin.failure(for: error))
                }
            }
        }
    }
}

struct PTATool: View {
    let session: PTASession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let failure = session.failure { Text(failure).foregroundStyle(.secondary) }
                if session.connected, let entry = session.entry {
                    LearningTimeline(dates: entry.rows.flatMap { [$0.startTime, $0.deadline].compactMap { $0 } }) { now in
                        let open = entry.rows.filter { $0.status(at: now) == .open }
                        let upcoming = entry.rows.filter { $0.status(at: now) == .upcoming }
                        VStack(alignment: .leading, spacing: 16) {
                            if open.isEmpty && upcoming.isEmpty { Text("暂无未截止的题目集。") }
                            section("进行中", open)
                            section("未开始", upcoming)
                        }
                    }
                    Text("仅显示武汉科技大学题目集，包含已提交的题目集。时间均为北京时间。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if session.loading { LearningTaskPlaceholder(title: "进行中") }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .academicPage()
        .navigationTitle("PTA")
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

    private func section(_ title: LocalizedStringKey, _ rows: [PTATask]) -> some View {
        LearningTaskSection(title: title, count: rows.count) {
            ForEach(rows) { task in
                Link(destination: task.url) {
                    LearningTaskCard(course: task.groups.first?.name ?? task.organizationName,
                                     symbol: "terminal", title: task.title, kind: nil,
                                     deadline: task.submitDeadline ?? task.deadline, startsAt: task.startTime)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
