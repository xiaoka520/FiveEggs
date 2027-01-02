#if os(macOS)
import SwiftUI

struct CampusMenuBar: View {
    let source: CompanionDataSource?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let content = source?.content {
                TimelineView(.everyMinute) { context in
                    VStack(alignment: .leading, spacing: 12) {
                        event("下一节课", kind: .timetable) {
                            guard let schedule = content.schedule else { throw CampusShortcutData.Failure.schedule }
                            return try CampusShortcutData.next(schedule, after: context.date)
                        }
                        Divider()
                        event("下一场考试", kind: .exams) {
                            guard let exams = content.exams else { throw CampusShortcutData.Failure.exams }
                            return try CampusShortcutData.nextExam(exams, after: context.date)
                        }
                    }
                }
                Text(content.campusStatus == .ready ? "来自已保存的日程" : "暂时无法更新，显示已保存的日程")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Link("打开五颗蛋登录", destination: CampusWidgetKind.timetable.url)
            }
        }
        .padding(16)
        .frame(width: 300, alignment: .leading)
    }

    private func event(_ title: LocalizedStringKey, kind: CampusWidgetKind,
                       read: () throws -> CampusShortcutData.Entry) -> some View {
        let detail: String
        do {
            let item = try read()
            detail = item.datedDescription
        } catch { detail = error.localizedDescription }
        return Link(destination: kind.url) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title).font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right").accessibilityHidden(true)
                }
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .privacySensitive()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(kind == .exams ? "打开考试安排" : "打开课表")
    }
}
#endif
