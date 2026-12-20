import SwiftUI
import WUSTFoundation

struct ZhihuishuTool: View {
    let campus: CampusSession
    private var session: ZhihuishuSession { campus.zhihuishu }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if session.storageFailure {
                    Label("智慧树本机存储操作失败，请稍后重试。", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                }
                if session.failed {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("智慧树刷新失败", systemImage: "exclamationmark.triangle")
                        if let detail = session.failureDetail { Text(detail).font(.footnote) }
                        Button("重试") { session.refresh() }.buttonStyle(.bordered)
                    }.academicCard()
                }
                if let tasks = session.tasks {
                    if session.failed {
                        Text("下方为上次读取的结果。").font(.footnote).foregroundStyle(.secondary)
                    }
                    taskList(tasks)
                }
            }
            .frame(maxWidth: 720)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .academicPage()
        .navigationTitle("智慧树")
        .toolbar {
            LearningRefreshButton(loading: session.loading) { session.refresh() }
        }
        .onAppear { session.refreshOnAppear() }
    }

    private func taskList(_ tasks: [ZhihuishuCourseTask]) -> some View {
        let dates = Set(tasks.flatMap { [$0.startsAt, $0.deadline].compactMap { $0 } })
        return TimelineView(.explicit([Date.distantPast] + dates.sorted())) { context in
            let now = max(context.date, Date.now)
            let active = tasks.filter { !$0.isExpired(at: now) }
            VStack(alignment: .leading, spacing: 16) {
                if !session.issues.isEmpty && !session.loading {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("以下列表未能完整加载", systemImage: "exclamationmark.triangle")
                        ForEach(session.issues.indices, id: \.self) { i in
                            switch session.issues[i].list {
                            case .directory(let kind):
                                Text("\(Text(kind.label)) · \(Text("课程目录"))")
                            case .tasks(let course, let kind):
                                Text("\(Text(course.kind.label)) · \(course.name) · \(Text(kind == .exam ? "考试" : "作业"))")
                            }
                            Text(campusErrorMessage(session.issues[i].reason)).foregroundStyle(.secondary)
                        }
                    }.font(.footnote).academicCard()
                } else if active.isEmpty && !session.loading && !session.needsLogin && !session.failed {
                    ContentUnavailableView("暂无待办任务", systemImage: "checkmark.circle")
                }
                group("考试", tasks: active.filter { $0.kind == .exam }, now: now)
                group("作业", tasks: active.filter { $0.kind == .assignment }, now: now)
                Text("时间均为北京时间。").font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func group(_ title: LocalizedStringKey, tasks: [ZhihuishuCourseTask], now: Date) -> some View {
        LearningTaskSection(title: title, count: tasks.count) {
            ForEach(tasks) { task in
                LearningTaskCard(
                    course: task.course.name, symbol: task.kind == .exam ? "doc.text" : "pencil.line",
                    title: task.title, kind: Text(task.course.kind.label), deadline: task.deadline,
                    startsAt: task.startsAt, upcoming: task.startsAt.map { $0 > now } ?? false,
                    allowsLateSubmission: task.allowsLateSubmission, durationMinutes: task.durationMinutes
                )
            }
        }
    }
}

private extension ZhihuishuCourse.Kind {
    var label: LocalizedStringKey { self == .shared ? "共享课" : "翻转课" }
}

struct ZhihuishuSignIn: View {
    let session: ZhihuishuSession
    @State private var password = ""
    @State private var automaticLogin = true
    @State private var accepted = false
    @State private var verify = false
    @State private var retryClient: ZhihuishuClient?
    @State private var request: Task<Void, Never>?
    @State private var failed = false

    var body: some View {
        LearningSignInCard(title: "智慧树", busy: request != nil) {
            LearningCredentials(
                accountLabel: "学号",
                detail: session.sync.enabled
                               ? "登录成功后，智慧树账号和密码将保存到 iCloud 钥匙串。"
                               : "使用当前学号和智慧树密码登录。",
                account: .constant(session.studentID), password: $password,
                automaticLogin: $automaticLogin, accountLocked: true
            )
            Toggle("我已阅读并同意以下协议和隐私政策", isOn: $accepted)
                .font(.subheadline)
            ZhihuishuAgreements()
            LearningSignInButton(title: "手动验证并登录",
                                 issue: failed ? String(localized: "智慧树登录失败，请重试。") : nil,
                                 ready: accepted && !password.isEmpty,
                                 busy: request != nil) { retryClient = nil; verify = true }
            Link("在智慧树官网处理账号问题", destination: URL(string: "https://login.zhihuishu.com/")!)
                .font(.footnote)
        }
        .onAppear { password = (try? session.sync.credential(.zhihuishu))?.password ?? "" }
        .sheet(isPresented: $verify) {
            ZhihuishuCaptchaView(onVerified: { result in
                guard verify, request == nil, accepted else { return }
                verify = false
                failed = false
                request = Task {
                    defer { request = nil }
                    do {
                        let client = try retryClient ?? ZhihuishuClient(studentID: session.studentID)
                        retryClient = nil
                        do {
                            LearningLoginRetry.log("zhihuishu", "manualRequestStarted")
                            try await client.login(password: password, verification: result, hasAcceptedTerms: true)
                        } catch ZhihuishuLoginError.schoolChanged {
                            try Task.checkCancellation()
                            retryClient = client
                            verify = true
                            return
                        }
                        try Task.checkCancellation()
                        session.signedIn(client, password: password, automaticLogin: automaticLogin)
                    } catch {
                        if !Task.isCancelled {
                            LearningLoginRetry.log("zhihuishu", "manualFailed", error: error)
                            failed = true
                        }
                    }
                }
            }, onCancel: { verify = false; retryClient = nil })
            .id(retryClient != nil)
        }
        .onDisappear { request?.cancel(); retryClient = nil; password = "" }
    }
}

struct ZhihuishuConsentSheet: View {
    let onAccept: () -> Void
    let onCancel: () -> Void
    let onManual: () -> Void

    var body: some View {
        LearningSignInSheet(onCancel: onCancel) {
            LearningSignInCard(title: "智慧树", detail: "同意以下协议，并允许在本机使用当前学号和已保存的智慧树密码或教务密码自动登录智慧树。退出智慧树即可撤销。") {
                ZhihuishuAgreements()
                LearningSignInButton(title: "同意并登录", action: onAccept)
                LearningSignInAlternative(title: "使用智慧树密码手动登录", action: onManual)
            }
        }
    }
}

private struct ZhihuishuAgreements: View {
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { links }.fixedSize()
            VStack(alignment: .leading, spacing: 10) { links }
        }
        .font(.footnote)
    }

    @ViewBuilder private var links: some View {
        Link("用户协议", destination: URL(string: "https://login.zhihuishu.com/protocal")!)
        Link("隐私政策", destination: URL(string: "https://login.zhihuishu.com/privacyPolicy")!)
        Link("AI 服务协议", destination: URL(string: "https://zhs-app-h5.zhihuishu.com/#/aiAgreementv2")!)
    }
}
