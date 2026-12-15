import SwiftUI
import WUSTFoundation

struct ZhihuishuTool: View {
    let campus: CampusSession
    private var session: ZhihuishuSession { campus.zhihuishu }
    @Environment(\.dismiss) private var dismiss
    @State private var showManualLogin = false
    @State private var showConsent = false
    @State private var attemptedLogin = false
    @State private var automaticFailed = false
    private enum LoginPhase { case idle, check, approved, cancelled }
    @State private var phase = LoginPhase.check
    @State private var consentGranted = false
    @State private var confirmLogout = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if session.storageFailure {
                    Label("智慧树本机存储操作失败，请稍后重试。", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                }
                if session.needsLogin {
                    if phase == .cancelled && session.tasks != nil {
                        Button("登录智慧树") { phase = .check }.buttonStyle(.bordered)
                    } else if automaticFailed {
                        Label("无法自动登录智慧树", systemImage: "exclamationmark.triangle")
                        Button("手动登录") { showManualLogin = true }.buttonStyle(.bordered)
                        if session.tasks == nil && session.allowsAutomaticLogin {
                            Button("退出智慧树", role: .destructive) { confirmLogout = true }
                        }
                    } else if session.tasks == nil {
                        ProgressView("正在登录智慧树…").frame(maxWidth: .infinity)
                    }
                } else if session.failed {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("智慧树刷新失败", systemImage: "exclamationmark.triangle")
                        if let detail = session.failureDetail { Text(detail).font(.footnote) }
                        Button("重试") { session.refresh() }.buttonStyle(.bordered)
                    }.academicCard()
                }
                if let tasks = session.tasks {
                    if session.failed || (session.needsLogin && (automaticFailed || phase == .cancelled)) {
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
            if !session.needsLogin {
                LearningRefreshButton(loading: session.loading) { session.refresh() }
            } else if session.tasks != nil && !automaticFailed && phase != .cancelled {
                ProgressView().controlSize(.small).accessibilityLabel("正在刷新任务…")
            }
            if !session.needsLogin || session.tasks != nil {
                Menu {
                    Button("退出智慧树", role: .destructive) { confirmLogout = true }
                } label: { Label("更多", systemImage: "ellipsis.circle") }
            }
        }
        .confirmationDialog("退出智慧树？", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("退出智慧树", role: .destructive) { phase = .cancelled; session.signOut(); dismiss() }
        } message: { Text("将撤销自动登录授权并清除任务缓存。开启同步时，也会移除同步的智慧树会话和独立密码。") }
        .onAppear { session.refreshOnAppear() }
        .task(id: session.needsLogin && !session.loading ? phase : .idle) {
            guard session.needsLogin, !session.loading, phase != .cancelled else { return }
            automaticFailed = false
            #if os(iOS) || os(macOS)
            do {
                guard !attemptedLogin, try campus.hasSavedTeachingPassword() else {
                    automaticFailed = true
                    return
                }
                if session.allowsAutomaticLogin {
                    await automaticLogin()
                } else {
                    showConsent = true
                }
            } catch { automaticFailed = true }
            #else
            automaticFailed = true
            #endif
        }
        .sheet(isPresented: $showConsent, onDismiss: {
            if consentGranted {
                phase = .approved
            } else {
                phase = .cancelled
                if session.tasks == nil { dismiss() }
            }
        }) {
            ZhihuishuConsentSheet {
                session.grantAutomaticLogin()
                consentGranted = true
                showConsent = false
            } onCancel: {
                showConsent = false
            }
        }
        .onChange(of: session.needsLogin) { _, needed in
            if !needed {
                consentGranted = false
                phase = .check
            }
        }
        .sheet(isPresented: $showManualLogin) {
            ScrollView {
                if session.sync.enabled {
                    SyncedZhihuishuLogin(session: session) { client, password in
                        attemptedLogin = true
                        showManualLogin = false
                        session.signedIn(client, password: password)
                    }
                } else {
                    ZhihuishuLoginView(studentID: session.studentID, lockStudentID: true, manualOnly: true,
                        onSignedIn: { client in
                            attemptedLogin = true
                            showManualLogin = false
                            session.signedIn(client)
                        }, onCancel: { showManualLogin = false })
                }
            }
            #if os(macOS)
            .frame(width: 460, height: 480)
            #endif
        }
    }

    #if os(iOS) || os(macOS)
    private func automaticLogin() async {
        do {
            try Task.checkCancellation()
            guard let password = try campus.teachingPasswordForZhihuishuAfterConsent(), !password.isEmpty else {
                automaticFailed = true
                return
            }
            attemptedLogin = true
            try await session.signInWithConsent(password: password)
        } catch {
            guard !Task.isCancelled else { return }
            automaticFailed = true
        }
    }
    #endif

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

private struct SyncedZhihuishuLogin: View {
    let session: ZhihuishuSession
    let signedIn: (ZhihuishuClient, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var accepted = false
    @State private var verify = false
    @State private var request: Task<Void, Never>?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("登录智慧树").font(.headline)
            Text(verbatim: session.studentID)
            SecureField("智慧树密码", text: $password).textFieldStyle(.roundedBorder)
            Text("登录成功后，智慧树账号和密码将保存到 iCloud 钥匙串。").font(.footnote)
            Toggle("我已阅读并同意以下协议和隐私政策", isOn: $accepted)
            HStack { ZhihuishuConsentSheet.agreements }.font(.footnote)
            if failed { Text("智慧树登录失败，请重试。").foregroundStyle(.red) }
            HStack {
                Button("取消") { dismiss() }
                Spacer()
                if request != nil { ProgressView() }
                Button("手动验证并登录") { verify = true }
                    .disabled(!accepted || password.isEmpty)
            }
        }
        .padding(24)
        .disabled(request != nil)
        .onAppear { password = (try? session.sync.credential(.zhihuishu))?.password ?? "" }
        .sheet(isPresented: $verify) {
            ZhihuishuCaptchaView(onVerified: { result in
                guard verify, request == nil, accepted else { return }
                verify = false
                failed = false
                request = Task {
                    defer { request = nil }
                    do {
                        let client = try ZhihuishuClient(studentID: session.studentID)
                        try await client.login(password: password, verification: result, hasAcceptedTerms: true)
                        try Task.checkCancellation()
                        signedIn(client, password)
                    } catch { if !Task.isCancelled { failed = true } }
                }
            }, onCancel: { verify = false })
        }
        .onDisappear { request?.cancel(); password = "" }
    }
}

private struct ZhihuishuConsentSheet: View {
    let onAccept: () -> Void
    let onCancel: () -> Void
    @State private var height: CGFloat = 246

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("登录智慧树").font(.headline)
                Text("同意以下协议，并允许在本机使用当前学号和已保存的智慧树密码或教务密码自动登录智慧树。退出智慧树即可撤销。")
                    .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { Self.agreements }.fixedSize()
                    VStack(alignment: .leading, spacing: 10) { Self.agreements }
                }
                .font(.footnote)
                HStack {
                    Button("取消", action: onCancel)
                    Spacer()
                    Button("同意并登录", action: onAccept).buttonStyle(.borderedProminent)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 26)
            .padding(.bottom, 16)
            .frame(maxWidth: 460)
            .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { height = $0 }
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        #if os(iOS)
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
        #elseif os(macOS)
        .frame(width: 460, height: height)
        #endif
    }

    @ViewBuilder static var agreements: some View {
        Link("用户协议", destination: URL(string: "https://login.zhihuishu.com/protocal")!)
        Link("隐私政策", destination: URL(string: "https://login.zhihuishu.com/privacyPolicy")!)
        Link("AI 服务协议", destination: URL(string: "https://zhs-app-h5.zhihuishu.com/#/aiAgreementv2")!)
    }
}
