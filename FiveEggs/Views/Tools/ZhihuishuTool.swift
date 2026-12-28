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
                if session.loading && session.tasks == nil { LearningTaskPlaceholder(title: "作业") }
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
                                Text("\(Text(kind.label)) \(Text("课程目录"))")
                            case .tasks(let course, let kind):
                                Text("\(Text(course.kind.label)) \(course.name) \(Text(kind == .exam ? "考试" : "作业"))")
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

struct ZhihuishuConsentSheet: View {
    let onAccept: () -> Void
    let onCancel: () -> Void

    var body: some View {
        LearningSignInSheet(onCancel: onCancel) {
            LearningSignInCard(title: "智慧树", detail: "同意以下协议，并允许通过学校统一认证自动登录智慧树。授权可随学习平台同步，退出智慧树即可撤销。") {
                ZhihuishuAgreements()
                LearningSignInButton(title: "同意并登录", action: onAccept)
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
