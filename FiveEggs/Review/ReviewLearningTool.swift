import SwiftUI

/// No account, network client or persistent storage is used by this page.
struct ReviewLearningTool: View {
    let tool: CampusTool
    @Environment(ReviewDemoState.self) private var review
    @State private var refreshing = false
    @State private var refreshed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("以下为离线示例，不会连接学习平台或读取真实账号。")
                    .font(.footnote).foregroundStyle(.secondary)
                if review.disconnectedPlatforms.contains(tool) {
                    Button("使用示例账号登录") {
                        review.disconnectedPlatforms.remove(tool)
                    }.buttonStyle(.borderedProminent)
                } else {
                    if refreshed {
                        Label("示例任务已刷新", systemImage: "checkmark.circle").font(.footnote)
                    }
                    tasks
                    Text("时间均为北京时间。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .academicPage()
        .navigationTitle(Text(tool.title))
        .fiveEggsInlineTitle()
        .toolbar {
            if !review.disconnectedPlatforms.contains(tool) {
                LearningRefreshButton(loading: refreshing) { refreshing = true }
                Menu {
                    Button("退出示例账号") {
                        review.disconnectedPlatforms.insert(tool)
                        refreshing = false
                        refreshed = false
                    }
                } label: { Label("更多", systemImage: "ellipsis.circle") }
            }
        }
        .task(id: refreshing) {
            guard refreshing else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            refreshed = true
            refreshing = false
        }
    }

    @ViewBuilder private var tasks: some View {
        let start = review.learningDate.addingTimeInterval(86400)
        let due = start.addingTimeInterval(86400)
        if tool == .weLearn {
            LearningTaskSection(title: "未完成", count: 2) {
                LearningTaskCard(course: String(localized: "大学英语"), symbol: "book.pages",
                                 title: "Unit 3 · Listening", kind: Text("听力练习"), deadline: due)
                LearningTaskCard(course: String(localized: "大学英语"), symbol: "book.pages",
                                 title: "Unit 4 · Reading", kind: Text("阅读练习"), deadline: nil)
            }
        } else {
            let shared = tool == .zhihuishu
            LearningTaskSection(title: "考试", count: 1) {
                LearningTaskCard(course: String(localized: "高等数学"), symbol: "doc.text",
                                 title: String(localized: "期中测验"), kind: shared ? Text("共享课") : nil,
                                 deadline: start.addingTimeInterval(7200), startsAt: start, upcoming: true,
                                 durationMinutes: 60)
            }
            LearningTaskSection(title: "作业", count: 1) {
                LearningTaskCard(course: String(localized: "程序设计基础"), symbol: "pencil.line",
                                 title: String(localized: "循环与条件判断"), kind: shared ? Text("翻转课") : Text("AI 实践"),
                                 deadline: due, estimated: !shared, allowsLateSubmission: shared)
            }
        }
    }
}
