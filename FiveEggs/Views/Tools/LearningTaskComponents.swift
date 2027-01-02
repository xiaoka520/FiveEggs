import SwiftUI

/// Refresh only when a task changes state. No recurring timer for a static list.
struct LearningTimeline<Content: View>: View {
    let dates: [Date]
    @ViewBuilder let content: (Date) -> Content

    @Environment(\.scenePhase) private var phase
    @State private var lastBoundary = Date.distantPast

    var body: some View {
        content(max(lastBoundary, Date.now))
            .task(id: phase == .active ? dates : nil) {
                guard phase == .active else { return }
                let start = Date.now
                lastBoundary = start
                for boundary in Set(dates).sorted() where boundary > start {
                    while boundary > Date.now {
                        do { try await Task.sleep(for: .seconds(max(0, boundary.timeIntervalSinceNow))) }
                        catch { return }
                    }
                    guard !Task.isCancelled else { return }
                    if boundary > lastBoundary { lastBoundary = boundary }
                }
            }
    }
}

struct LearningRefreshButton: View {
    let loading: Bool
    let refresh: () -> Void

    var body: some View {
        Button(action: refresh) {
            Image(systemName: "arrow.clockwise")
                .opacity(loading ? 0 : 1)
                .overlay {
                    if loading { ProgressView().controlSize(.small) }
                }
        }
        .accessibilityLabel(loading ? Text("正在刷新任务…") : Text("刷新任务"))
        .disabled(loading)
        .keyboardShortcut("r", modifiers: .command)
    }
}

struct LearningTaskPlaceholder: View {
    let title: LocalizedStringKey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.headline)
            Text("—").foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue("正在刷新任务…")
    }
}

struct LearningTaskSection<Rows: View>: View {
    let title: LocalizedStringKey
    let count: Int
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        if count > 0 {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.headline).foregroundStyle(Color.primary)
                    Text(count, format: .number).rollingValue().foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                rows()
            }
        }
    }
}

struct LearningTaskCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let course: String
    let symbol: String
    let title: String
    let kind: Text?
    let deadline: Date?
    var estimated = false
    var startsAt: Date?
    var upcoming = false
    var allowsLateSubmission = false
    var durationMinutes: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(course, systemImage: symbol)
            Text(title)
                .font(.headline)
                .foregroundStyle(Color.primary)
                .fixedSize(horizontal: false, vertical: true)
            if let kind { kind }
            if upcoming { Text("未开始") }
            if let startsAt { dateRow("开放", startsAt) }
            if let deadline { dateRow(estimated ? "截止约" : "截止", deadline) }
            else { Text("未注明截止时间") }
            if allowsLateSubmission { Text("可迟交") }
            if let durationMinutes { Text("考试时长 \(durationMinutes) 分钟") }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .environment(\.timeZone, TimeZone(identifier: "Asia/Shanghai")!)
        .academicCard()
    }

    private func dateRow(_ label: LocalizedStringKey, _ date: Date) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
        return layout {
            Text(label)
            Text(date, format: .dateTime.year().month().day().hour().minute())
        }
    }
}
