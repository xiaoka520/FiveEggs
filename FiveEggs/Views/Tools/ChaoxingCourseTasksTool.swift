import SwiftUI
import WUSTFoundation

struct ChaoxingCourseTasksTool: View {
    let campus: CampusSession
    @State private var refreshID = 0
    @State private var loading = true
    private static let key = "chaoxing.courseTasks"

    private nonisolated struct Snapshot: Sendable {
        let tasks: [ChaoxingCourseTask]
        let missing: [ChaoxingCourseTasks.MissingList]
    }

    var body: some View {
        ScrollView {
            ToolQuery(query: true, load: { _ in
                let result = try await campus.fetchChaoxingCourseTasks()
                return Snapshot(tasks: result.exams + result.assignments, missing: result.missingLists)
            }, restore: { query in
                guard let tasks = await campus.cache.read([ChaoxingCourseTask].self, key: Self.key, query: query) else { return nil }
                return Snapshot(tasks: tasks, missing: [])
            }, store: { query, result, token in
                guard result.missing.isEmpty else { return }
                await campus.cache.write(result.tasks, key: Self.key, query: query, expected: token)
            }, cacheState: { await campus.cache.state() }, refreshID: refreshID,
               content: { taskContent($0, loading: false) },
               loadingContent: { taskContent($0, loading: $1) })
            .frame(maxWidth: 720)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .academicPage()
        .navigationTitle("超星任务")
        .toolbar {
            LearningRefreshButton(loading: loading) { refreshID += 1 }
        }
    }

    private func taskContent(_ snapshot: Snapshot?, loading: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if let snapshot { taskList(snapshot) }
        }
        .onChange(of: loading, initial: true) { _, value in self.loading = value }
    }

    private func taskList(_ snapshot: Snapshot) -> some View {
        let deadlines = Set(snapshot.tasks.compactMap(\.deadline)).sorted()
        return TimelineView(.explicit([Date.distantPast] + deadlines)) { context in
            let now = max(context.date, Date.now)
            let active = snapshot.tasks.filter { !$0.isExpired(at: now) }
            VStack(alignment: .leading, spacing: 16) {
                if !snapshot.missing.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("以下列表未能完整加载", systemImage: "exclamationmark.triangle")
                            .fontWeight(.medium)
                        ForEach(snapshot.missing.indices, id: \.self) { i in
                            let list = snapshot.missing[i]
                            Text("\(list.courseName) · \(Text(list.icon.label))")
                            Text(campusErrorMessage(list.reason)).foregroundStyle(.secondary)
                        }
                    }
                    .font(.footnote)
                    .academicCard()
                }
                if active.isEmpty && snapshot.missing.isEmpty && !loading {
                    ContentUnavailableView("暂无待办任务", systemImage: "checkmark.circle")
                } else {
                    group("考试", tasks: active.filter { $0.icon == .exam })
                    group("作业", tasks: active.filter { $0.icon != .exam })
                }
                Text("仅显示根目录中的在学课程。截止时间为北京时间，带“约”的时间由倒计时估算。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func group(_ title: LocalizedStringKey, tasks: [ChaoxingCourseTask]) -> some View {
        LearningTaskSection(title: title, count: tasks.count) {
            ForEach(tasks.indices, id: \.self) { i in
                let task = tasks[i]
                LearningTaskCard(
                    course: task.courseName, symbol: task.icon.symbol, title: task.title,
                    kind: Text(task.icon.label), deadline: task.deadline,
                    estimated: !(task.remainingText ?? "").isEmpty
                )
            }
        }
    }
}

private extension ChaoxingCourseTask.Icon {
    var label: LocalizedStringKey {
        switch self {
        case .exam: "考试"
        case .homework: "作业"
        case .aiPractice: "AI 实践"
        }
    }

    var symbol: String {
        switch self {
        case .exam: "doc.text"
        case .homework: "pencil.line"
        case .aiPractice: "sparkles"
        }
    }
}
