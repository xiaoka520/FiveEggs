import SwiftUI

@main
struct FiveEggsWatchApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var sync = WatchSync()
    @AppStorage("watchShowsCourseColors") private var showsCourseColors = true
    @State private var page: WatchPage = {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--watch-preview"), let page = arguments.compactMap(WatchPage.init(rawValue:)).first {
            return page
        }
        #endif
        return .laundry
    }()

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                let content = sync.snapshot?.content
                TabView(selection: $page) {
                    WatchLaundry(content: content)
                        .tag(WatchPage.laundry)
                    WatchTimetable(schedule: content?.schedule, campusStatus: content?.campusStatus,
                                   showsCourseColors: showsCourseColors)
                        .tag(WatchPage.timetable)
                    WatchExams(exams: content?.exams)
                        .tag(WatchPage.exams)
                    WatchSettings(sync: sync, showsCourseColors: $showsCourseColors)
                        .tag(WatchPage.settings)
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                .navigationTitle(page.title)
            }
            .onOpenURL { url in
                guard let destination = CampusWidgetKind(url: url),
                      let target = WatchPage(rawValue: destination.rawValue) else { return }
                page = target
            }
            .onChange(of: scenePhase, initial: true) {
                if scenePhase == .active { sync.requestRefresh() }
            }
        }
        .backgroundTask(.watchConnectivity) {
            await sync.processBackgroundDelivery()
        }
    }
}

private enum WatchPage: String {
    case laundry, timetable, exams, settings

    var title: LocalizedStringKey {
        switch self {
        case .laundry: "洗衣"
        case .timetable: "课表"
        case .exams: "考试"
        case .settings: "设置"
        }
    }
}

private struct WatchSettings: View {
    let sync: WatchSync
    @Binding var showsCourseColors: Bool

    var body: some View {
        List {
            Section("课表") {
                Toggle("课程配色", isOn: $showsCourseColors)
            }

            Section {
                Button("从 iPhone 同步", systemImage: "arrow.clockwise") {
                    sync.requestRefresh(manual: true)
                }
            } footer: {
                if let message = sync.refreshMessage {
                    Text(message)
                } else if let snapshot = sync.snapshot, snapshot.content != nil {
                    Text("同步于 \(snapshot.sentAt.formatted(date: .abbreviated, time: .shortened))")
                } else {
                    Text("在配对的 iPhone 上打开五颗蛋并登录。")
                }
            }
        }
    }
}

private struct WatchTimetable: View {
    let schedule: WatchSnapshot.Schedule?
    let campusStatus: WatchSnapshot.CampusStatus?
    let showsCourseColors: Bool
    @Environment(\.colorScheme) private var colorScheme
    @State private var dayOffset = 0

    var body: some View {
        let courseOrder = CourseTint.order(for: schedule?.courses.map(\.name) ?? [])
        TimelineView(.everyMinute) { context in
            let calendar = WatchSnapshot.calendar
            let today = calendar.startOfDay(for: context.date)
            let day = calendar.date(byAdding: .day, value: dayOffset, to: today) ?? today
            List {
                if let schedule {
                    let firstDay = min(today, schedule.firstMonday)
                    let lastTeachingDay = calendar.date(byAdding: .day, value: schedule.totalWeeks * 7 - 1,
                                                        to: schedule.firstMonday) ?? today
                    let lastDay = max(today, lastTeachingDay)
                    HStack(spacing: 2) {
                        dayButton(-1, icon: "chevron.left", title: "前一天").disabled(day <= firstDay)
                        Spacer(minLength: 1)
                        VStack(spacing: 1) {
                            Text(dayOffset == 0 ? String(localized: "今天") : dayOffset == 1 ? String(localized: "明天") : day.formatted(campusDate(.dateTime.weekday(.wide))))
                                .font(.footnote.weight(.semibold))
                            Text(day.formatted(campusDate(.dateTime.month().day())))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 1)
                        dayButton(1, icon: "chevron.right", title: "后一天").disabled(day >= lastDay)
                    }
                    let courses = schedule.courses(on: day)
                    if courses.isEmpty {
                        Text("这天没有课").foregroundStyle(.secondary)
                    }
                    ForEach(Array(courses.enumerated()), id: \.offset) { _, course in
                        courseRow(course, tint: CourseTint(name: course.name, order: courseOrder))
                    }
                } else {
                    ContentUnavailableView("课表待同步", systemImage: "calendar")
                        .watchPlaceholder()
                }

                if campusStatus == .signInRequired {
                    Text("请在 iPhone 重新登录校园账号")
                        .font(.footnote).foregroundStyle(.orange)
                } else if campusStatus == .unavailable {
                    Text("教务暂时无法连接")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func courseRow(_ course: WatchSnapshot.Course, tint: CourseTint) -> some View {
        let row = VStack(alignment: .leading, spacing: 3) {
            Text(course.time ?? course.sections)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(showsCourseColors ? tint.dot(colorScheme) : Color.secondary)
            Text(course.name)
                .font(.headline)
                .foregroundStyle(showsCourseColors ? tint.text(colorScheme) : Color.primary)
            if let location = course.location {
                Label(location, systemImage: "mappin")
                    .font(.caption2)
                    .foregroundStyle(showsCourseColors ? tint.text(colorScheme).opacity(0.82) : Color.secondary)
            }
        }
        .padding(.vertical, 2)

        if showsCourseColors {
            row.listRowBackground(RoundedRectangle(cornerRadius: 16).fill(tint.fill(colorScheme)))
        } else {
            row
        }
    }

    private func dayButton(_ offset: Int, icon: String, title: LocalizedStringKey) -> some View {
        Button {
            dayOffset += offset
        } label: {
            Image(systemName: icon)
                .frame(width: 30, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(title)
    }
}

private struct WatchLaundry: View {
    let content: WatchSnapshot.Content?

    var body: some View {
        List {
            if let content {
                if content.laundrySignedIn {
                    if let washers = content.washers, !washers.isEmpty {
                        Section("正在洗衣") {
                            ForEach(Array(washers.enumerated()), id: \.offset) { _, washer in
                                runningWasher(washer)
                            }
                        }
                    }
                } else {
                    Section {
                        Text("登录物联网设备账户后可查看正在洗的洗衣机").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                idleSection(content.idleMachines)
            } else {
                ContentUnavailableView("洗衣状态待同步", systemImage: "washer",
                                       description: Text("在配对的 iPhone 上打开五颗蛋。"))
                    .watchPlaceholder()
            }
        }
    }

    @ViewBuilder
    private func runningWasher(_ washer: WatchSnapshot.Washer) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(washer.name).font(.headline)
            if let end = washer.estimatedEnd {
                TimelineView(.explicit([min(.now, end), end])) { context in
                    if end > context.date {
                        Text(timerInterval: context.date...end, countsDown: true, showsHours: true)
                            .font(.system(.title2, design: .rounded, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.mint)
                            .accessibilityLabel("预计剩余时间")
                    } else {
                        Text("预计时间已到").font(.footnote).foregroundStyle(.orange)
                    }
                }
            } else {
                Text("等待剩余时间").font(.footnote).foregroundStyle(.secondary)
            }
            if let location = washer.location {
                Text(location).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func idleSection(_ idle: WatchSnapshot.IdleMachines?) -> some View {
        if let idle {
            Section {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("\(idle.idleCount)")
                        .font(.system(.title, design: .rounded, weight: .bold).monospacedDigit())
                        .foregroundStyle(idle.idleCount > 0 ? Color.teal : Color.secondary)
                    Text("台空闲").font(.headline)
                    Spacer(minLength: 2)
                    Text("共关注 \(idle.machines.count) 台").font(.caption2).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                ForEach(Array(idle.machines.enumerated()), id: \.offset) { _, machine in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(machine.isIdle ? Color.teal : Color.secondary.opacity(0.5))
                            .frame(width: 9, height: 9)
                        Text(machine.name).font(.body)
                        Spacer(minLength: 4)
                        Text(machine.isIdle ? "空闲" : "使用中")
                            .font(.footnote.weight(machine.isIdle ? .semibold : .regular))
                            .foregroundStyle(machine.isIdle ? Color.teal : Color.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            } header: {
                Text(idle.shopName)
            }
        } else {
            Section {
                Text("在 iPhone 的「饮水洗衣」里关注几台洗衣机后，这里会显示它们是否空闲。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

private struct WatchExams: View {
    let exams: [WatchSnapshot.Exam]?

    var body: some View {
        TimelineView(.everyMinute) { context in
            List {
                if let exams {
                    if exams.isEmpty {
                        ContentUnavailableView("暂无考试安排", systemImage: "list.bullet.clipboard")
                            .watchPlaceholder()
                    }
                    let dated = exams.compactMap { exam in exam.start.map { (exam, $0) } }.sorted { $0.1 < $1.1 }
                    let upcoming = dated.filter { ($0.0.end ?? $0.1) >= context.date }.map(\.0)
                    let finished = dated.filter { ($0.0.end ?? $0.1) < context.date }.reversed().map(\.0)
                    let undated = exams.filter { $0.start == nil }
                    if !upcoming.isEmpty {
                        Section("接下来") { rows(upcoming) }
                    }
                    if !undated.isEmpty {
                        Section("时间待定") { rows(undated) }
                    }
                    if !finished.isEmpty {
                        Section("已结束") { rows(finished) }
                    }
                } else {
                    ContentUnavailableView("考试安排待同步", systemImage: "list.bullet.clipboard")
                        .watchPlaceholder()
                }
            }
        }
    }

    private func rows(_ exams: [WatchSnapshot.Exam]) -> some View {
        ForEach(Array(exams.enumerated()), id: \.offset) { _, exam in
            VStack(alignment: .leading, spacing: 3) {
                Text(exam.name).font(.headline)
                Text(exam.time ?? exam.start?.formatted(campusDate(.dateTime.month().day().hour().minute())) ?? String(localized: "时间待定"))
                    .font(.caption2).foregroundStyle(.orange)
                if let location = exam.location {
                    Label(location, systemImage: "mappin").font(.caption2).foregroundStyle(.secondary)
                }
                let details = [exam.campus, exam.seat.map { String(localized: "座位 \($0)") }].compactMap { $0 }
                if !details.isEmpty {
                    Text(details.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
        }
    }
}

private func campusDate(_ format: Date.FormatStyle) -> Date.FormatStyle {
    var format = format
    format.timeZone = WatchSnapshot.calendar.timeZone
    return format
}

extension View {
    /// `List` 里的占位图会被行内边距推偏；去掉行背景并撑满宽度，让图标和文字居中。
    func watchPlaceholder() -> some View {
        listRowBackground(Color.clear)
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
    }
}
