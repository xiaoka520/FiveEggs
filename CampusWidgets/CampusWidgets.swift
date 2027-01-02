import SwiftUI
import WidgetKit

@main
struct FiveEggsWidgetBundle: WidgetBundle {
    var body: some Widget {
        TimetableWidget()
        ExamsWidget()
        LaundryWidget()
        #if os(iOS)
        CampusCodeControl()
        #endif
    }
}

private struct TimetableWidget: Widget {
    var body: some WidgetConfiguration { CampusWidgetKind.timetable.configuration }
}

private struct ExamsWidget: Widget {
    var body: some WidgetConfiguration { CampusWidgetKind.exams.configuration }
}

private struct LaundryWidget: Widget {
    var body: some WidgetConfiguration { CampusWidgetKind.laundry.configuration }
}

private extension CampusWidgetKind {
    @MainActor
    var configuration: some WidgetConfiguration {
        StaticConfiguration(kind: identifier, provider: CampusWidgetProvider(kind: self)) { entry in
            CampusWidgetView(entry: entry)
        }
        .configurationDisplayName(title)
        .description(description)
        .supportedFamilies(families)
    }

    private var families: [WidgetFamily] {
        #if os(watchOS)
        [.accessoryRectangular, .accessoryCircular, .accessoryCorner, .accessoryInline]
        #elseif os(iOS)
        (self == .timetable ? [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge] : [.systemSmall, .systemMedium])
            + [.accessoryRectangular, .accessoryCircular, .accessoryInline]
        #elseif os(visionOS)
        self == .timetable ? [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge] : [.systemSmall, .systemMedium]
        #else
        self == .timetable ? [.systemSmall, .systemMedium, .systemLarge] : [.systemSmall, .systemMedium]
        #endif
    }
}

private struct CampusWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.colorScheme) private var colorScheme
    #if os(iOS)
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    #endif
    let entry: CampusWidgetEntry

    private var kind: CampusWidgetKind { entry.kind }

    var body: some View {
        Group {
            switch family {
            #if os(iOS)
            // StandBy uses the small, vibrant, background-free presentation.
            // Keep tinted Home Screen widgets and full-color CarPlay on the normal layout.
            case .systemSmall where renderingMode == .vibrant && !showsBackground
                && UIDevice.current.userInterfaceIdiom == .phone:
                standBy
            #endif
            #if os(iOS) || os(watchOS)
            case .accessoryInline:
                Label { inline } icon: { Image(systemName: kind.icon) }
            case .accessoryCircular:
                circular
            case .accessoryRectangular:
                #if os(watchOS)
                if let course = entry.upcomingClass {
                    upcomingClassCard(course)
                } else {
                    rectangular
                }
                #else
                rectangular
                #endif
            #if os(watchOS)
            case .accessoryCorner:
                Image(systemName: kind.icon)
                    .font(.title3)
                    .widgetAccentable()
                    .widgetLabel { metric }
            #endif
            #endif
            #if !os(watchOS)
            case .systemMedium:
                medium
            case .systemLarge, .systemExtraLarge:
                large
            #endif
            default:
                small
            }
        }
        .widgetURL(kind.url)
        .accessibilityElement(children: .combine)
        .containerBackground(for: .widget) {
            if renderingMode == .fullColor {
                kind.tint.opacity(colorScheme == .dark ? 0.18 : 0.09)
            }
        }
    }

    private var heading: some View {
        Label {
            Text(kind.title).foregroundStyle(.primary)
        } icon: {
            Image(systemName: kind.icon)
                .foregroundStyle(renderingMode == .fullColor ? kind.tint : .primary)
                .widgetAccentable()
        }
        .font(.caption.weight(.semibold))
        .lineLimit(1)
    }

    #if os(iOS)
    private var standByTint: Color {
        switch kind {
        case .timetable: Color(red: 0.39, green: 0.91, blue: 0.76)
        case .laundry: Color(red: 0.41, green: 0.75, blue: 1)
        case .exams: Color(red: 1, green: 0.73, blue: 0.41)
        }
    }

    @ViewBuilder
    private var standBy: some View {
        if let event = entry.first {
            VStack(alignment: .leading, spacing: 6) {
                if kind == .laundry, let end = event.end {
                    standByLaundry(event, end: end)
                } else {
                    let course = kind == .timetable
                    let ongoing = (event.start ?? .distantFuture) <= entry.date
                    HStack(spacing: 5) {
                        Image(systemName: course ? "book.closed.fill" : "pencil.and.list.clipboard")
                            .accessibilityHidden(true)
                        if ongoing { eventStatus(event) }
                        else { Text(course ? "下一节课" : "下一场考试") }
                    }
                    .foregroundStyle(standByTint)
                    Text(event.name)
                        .font(.system(size: 23, weight: .bold))
                        .lineLimit(2)
                    if let room = event.location, !room.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "mappin.and.ellipse").accessibilityHidden(true)
                            Text(room).truncationMode(.middle)
                        }
                        .foregroundStyle(.secondary)
                        .layoutPriority(1)
                    }
                    standByTime(event, ongoing: ongoing)
                        .foregroundStyle(standByTint)
                        .monospacedDigit()
                }
            }
            .font(.system(size: 15, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .privacySensitive()
        } else {
            small
        }
    }

    @ViewBuilder
    private func standByTime(_ event: CampusWidgetEvent, ongoing: Bool) -> some View {
        let calendar = WatchSnapshot.calendar
        if ongoing, let end = event.end {
            Text("\(campusTime(end)) 结束")
        } else if let start = event.start, calendar.isDate(start, inSameDayAs: entry.date) {
            ViewThatFits(in: .horizontal) {
                Text("\(eventTime(event, includeDay: false)) 还有\(Text(start, style: .relative))")
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize()
                eventTime(event, includeDay: false)
            }
        } else if let start = event.start,
                  let tomorrow = calendar.date(byAdding: .day, value: 1, to: entry.date),
                  calendar.isDate(start, inSameDayAs: tomorrow) {
            Text("明天 \(eventTime(event, includeDay: false))")
        } else {
            eventTime(event, includeDay: true)
        }
    }

    @ViewBuilder
    private func standByLaundry(_ event: CampusWidgetEvent, end: Date) -> some View {
        Label(end > entry.date ? "洗涤中" : "预计到时", systemImage: "washer.fill")
            .foregroundStyle(standByTint)
        if end > entry.date {
            eventTime(event, includeDay: false)
                .font(.system(size: 42, weight: .bold, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.55)
        }
        Text([event.location, event.name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  "))
            .foregroundStyle(.secondary)
            .truncationMode(.middle)
        if let created = event.orderCreatedAt, created <= entry.date, entry.date < end {
            ProgressView(timerInterval: created...end, countsDown: false)
                .progressViewStyle(.linear)
                .labelsHidden()
                .tint(standByTint)
                .accessibilityLabel("预计洗涤进度")
        }
    }
    #endif

    private var small: some View {
        VStack(alignment: .leading, spacing: 5) {
            heading
            Spacer(minLength: 0)
            featured
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    #if !os(watchOS)
    private var medium: some View {
        HStack(spacing: 12) {
            small
            if (kind == .timetable && entry.hasData) || entry.events.count > 1 {
                Divider()
                VStack(alignment: .leading, spacing: 7) {
                    Text(kind == .timetable ? "今日课程" : kind == .exams ? "后续考试" : "其他洗衣机")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    let rows = kind == .timetable ? entry.todayCourses : Array(entry.events.dropFirst())
                    if rows.isEmpty {
                        Text("今天没课").font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(Array(rows.prefix(3).enumerated()), id: \.offset) { _, event in
                        eventRow(event, showsLocation: false)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                heading
                Spacer(minLength: 8)
                Text(campusDay(entry.date))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            featured
            Divider()
            Text("今日课程")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if entry.todayCourses.isEmpty {
                Text(entry.hasData ? "今天没课" : "打开五颗蛋同步课表").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(Array(entry.todayCourses.prefix(family == .systemLarge ? 5 : 6).enumerated()), id: \.offset) { _, event in
                eventRow(event, showsLocation: true)
            }
            let hidden = entry.todayCourses.count - (family == .systemLarge ? 5 : 6)
            if hidden > 0 { Text("另有 \(hidden) 门课").font(.caption2).foregroundStyle(.secondary) }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func eventRow(_ event: CampusWidgetEvent, showsLocation: Bool) -> some View {
        HStack(spacing: 7) {
            eventTime(event, includeDay: kind == .exams)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .layoutPriority(1)
            Text(event.name).fontWeight(.medium)
            if showsLocation, let location = event.location {
                Spacer(minLength: 4)
                Text(location).foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .lineLimit(1)
        .privacySensitive()
    }

    #endif

    @ViewBuilder
    private var featured: some View {
        if let event = entry.first {
            VStack(alignment: .leading, spacing: 4) {
                eventStatus(event)
                Text(event.name)
                    .font(.headline)
                    .lineLimit(2)
                if let location = event.location {
                    Text(location).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .font(.footnote.weight(.medium))
            .privacySensitive()
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(emptyTitle).font(.headline)
                if !entry.hasData || kind == .laundry {
                    Text(entry.hasData ? "打开查看订单" : "打开五颗蛋同步")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    #if os(watchOS)
    private func upcomingClassCard(_ course: CampusWidgetEvent) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Text("下一节")
                Spacer(minLength: 2)
                eventTime(course, includeDay: false).monospacedDigit()
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .widgetAccentable()
            Text(course.name)
                .font(.footnote.weight(.medium))
            if let room = course.location, !room.isEmpty {
                HStack(spacing: 3) {
                    Image(systemName: "mappin").accessibilityHidden(true)
                    Text(room).truncationMode(.middle)
                }
                .font(.footnote.weight(.bold))
                .layoutPriority(1)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .frame(maxWidth: .infinity, alignment: .leading)
        .privacySensitive()
    }
    #endif

    #if os(iOS) || os(watchOS)
    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: kind.icon).widgetAccentable()
                if let event = entry.first {
                    eventStatus(event)
                        .privacySensitive()
                } else {
                    Text(kind.title)
                }
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)

            if let event = entry.first {
                Text(event.name)
                    .font(.system(.subheadline, design: .default, weight: .semibold))
                    .lineLimit(1)
                    .privacySensitive()
                if let location = event.location {
                    Text(location).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        .privacySensitive()
                }
            } else {
                Text(emptyTitle).font(.footnote.weight(.semibold)).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 1) {
                Image(systemName: kind.icon)
                    .font(.caption.weight(.semibold))
                    .widgetAccentable()
                metric
                    .font(.system(.caption2, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .minimumScaleFactor(0.65)
                    .lineLimit(1)
            }
            .padding(.horizontal, 3)
        }
    }

    @ViewBuilder
    private var metric: some View {
        if let event = entry.first {
            if let start = event.start, start <= entry.date {
                Text("进行中")
            } else if let start = event.start, !WatchSnapshot.calendar.isDate(start, inSameDayAs: entry.date) {
                Text(campusDay(start))
            } else {
                eventTime(event, includeDay: false)
            }
        } else {
            Text(entry.hasData ? "—" : "待同步")
        }
    }

    @ViewBuilder
    private var inline: some View {
        if let event = entry.first {
            Text(event.name).privacySensitive()
        } else {
            Text(emptyTitle)
        }
    }

    #endif

    private func eventStatus(_ event: CampusWidgetEvent) -> Text {
        if let start = event.start, start <= entry.date {
            return Text(kind == .timetable ? "上课中" : "考试中")
        }
        return eventTime(event, includeDay: true)
    }

    private func eventTime(_ event: CampusWidgetEvent, includeDay: Bool) -> Text {
        if kind == .laundry, let end = event.end {
            if end <= entry.date { return Text("预计到时") }
            return Text(timerInterval: entry.date...end, countsDown: true)
        }
        guard let start = event.start else { return Text(event.detail ?? String(localized: "待定")) }
        let time = campusTime(start)
        if includeDay && !WatchSnapshot.calendar.isDate(start, inSameDayAs: entry.date) {
            return Text("\(campusDay(start)) \(time)")
        }
        return Text(time)
    }

    private func campusTime(_ date: Date) -> String {
        var format = Date.FormatStyle(date: .omitted, time: .shortened)
        format.timeZone = WatchSnapshot.calendar.timeZone
        return date.formatted(format)
    }

    private func campusDay(_ date: Date) -> String {
        var format = Date.FormatStyle().month().day()
        format.timeZone = WatchSnapshot.calendar.timeZone
        return date.formatted(format)
    }

    private var emptyTitle: LocalizedStringKey {
        guard entry.hasData else { return "待同步" }
        switch kind {
        case .timetable: return "近期没有课程"
        case .exams: return "暂无已排期考试"
        case .laundry: return "暂无洗衣倒计时"
        }
    }
}

private extension CampusWidgetKind {
    var title: LocalizedStringKey {
        switch self {
        case .timetable: "课表"
        case .exams: "考试"
        case .laundry: "洗衣"
        }
    }

    var description: LocalizedStringKey {
        switch self {
        case .timetable: "查看今天的课程，以及下一节课的时间和教室。"
        case .exams: "查看近期考试的开考时间和考场。"
        case .laundry: "查看正在洗衣的设备和预计剩余时间。"
        }
    }

    var icon: String {
        switch self {
        case .timetable: "calendar"
        case .exams: "calendar.badge.clock"
        case .laundry: "washer"
        }
    }

    var tint: Color {
        switch self {
        case .timetable: Color(hue: 0.48, saturation: 0.85, brightness: 0.53)
        case .exams: Color(hue: 0.67, saturation: 0.55, brightness: 0.76)
        case .laundry: Color(hue: 0.06, saturation: 0.88, brightness: 0.84)
        }
    }
}

#if os(iOS)
private struct CampusCodeControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "top.listfx.FiveEggs.controls.code") {
            ControlWidgetButton(action: CampusCodeIntent()) {
                Label("校园身份码", systemImage: "qrcode")
            }
        }
        .displayName("校园身份码")
        .description("解锁后打开五颗蛋的校园身份码。")
    }
}
#endif
