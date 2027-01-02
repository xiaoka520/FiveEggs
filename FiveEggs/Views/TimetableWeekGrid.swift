
import SwiftUI
import WUSTFoundation

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 一周课表网格
///
/// - 每两节为一个时间段（1–2、3–4 …）。课程只要落在某个时间段里就填满那一格，跨段的课合并成一整块。
/// - 高度由父视图决定：给多高就把各时间段等分拉伸，最少保证每段 `minimumRowHeight`。
/// - 表头和浅色列标记今天，正在上课的卡片可使用 HDR 辉光。
/// - 换周时，两周都有的课留在原处，没有了的课淡出，新出现的课浮上来；表头日期像闹钟滚轮一样滚到新数字。
struct TimetableWeekGrid: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
    @Environment(\.colorSchemeContrast) private var contrast
    nonisolated static let showOtherWeeksKey = "timetableShowOtherWeeks"
    nonisolated static let currentCourseHDRKey = "timetableCurrentCourseHDR"
    static let currentCourseHDRDefault = true

    struct Day: Hashable {
        var title: String
        /// 几号；拿不到教学周日期时为 nil
        var dayOfMonth: Int?
        var isToday: Bool
    }

    let meetings: [CourseMeeting]
    let days: [Day]
    /// 显示的是第几周：往后翻时表头日期往上滚，往前翻时往下滚
    let week: Int
    let campus: TimetableCampus
    let now: Date
    let courseOrder: [String: Int]
    let accent: Color
    let textScale: CGFloat
    var selected: CourseMeeting? = nil
    let onSelect: (CourseMeeting) -> Void
    let onSelectEmptySlot: (Weekday, ClosedRange<Int>) -> Void

    @State private var canShowHDRGlow = true
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(TimetableWeekGrid.currentCourseHDRKey) private var currentCourseHDR = TimetableWeekGrid.currentCourseHDRDefault

    static let weekdayTitles = [
        String(localized: "周一"), String(localized: "周二"), String(localized: "周三"),
        String(localized: "周四"), String(localized: "周五"), String(localized: "周六"),
        String(localized: "周日"),
    ]

    @ScaledMetric(relativeTo: .caption2) private var scaledSmallText: CGFloat = 11
    @ScaledMetric(relativeTo: .caption) private var scaledCourseText: CGFloat = 12
    @ScaledMetric(relativeTo: .caption) private var compactCourseText: CGFloat = 11.5
    @ScaledMetric(relativeTo: .subheadline) private var scaledDateText: CGFloat = 17

    private var timeColumnWidth: CGFloat {
        #if os(macOS)
        36 * textScale
        #else
        32 * textScale
        #endif
    }

    private func gridFont(_ font: Font, size: CGFloat, weight: Font.Weight = .regular) -> Font {
        #if os(macOS)
        return .system(size: size * textScale, weight: weight)
        #else
        if textScale > 1 {
            let scaledSize = size == 11 ? scaledSmallText : (size == 12 ? scaledCourseText : scaledDateText)
            return .system(size: scaledSize * textScale, weight: weight)
        }
        return font.weight(weight)
        #endif
    }
    #if os(macOS)
    private static let columnSpacing: CGFloat = 5
    private static let rowSpacing: CGFloat = 5
    private static let cornerRadius: CGFloat = 13
    #else
    private static let columnSpacing: CGFloat = 3
    private static let rowSpacing: CGFloat = 3
    private static let cornerRadius: CGFloat = 9
    #endif
    private static let sessionSpacing: CGFloat = 10
    private static let minimumRowHeight: CGFloat = 56
    /// 上午 1–4 节、下午 5–8 节、晚上 9 节以后，段与段之间留更大的间隔
    private static let sessionBreaks: Set<Int> = [4, 8]

    /// 同样的分界换成行号（从 0 开始）：这些行下面留宽缝。缩略图也照这个画
    static var sessionBreakRows: Set<Int> {
        Set(sessionBreaks.map { $0 / 2 - 1 })
    }

    var body: some View {
        let slots = Self.slots(for: meetings)
        let gaps = slots.dropLast().map {
            Self.sessionBreaks.contains($0.upperBound) ? Self.sessionSpacing : Self.rowSpacing
        }
        let labels = slots.map { slotLabel(for: $0) }
        let columns = Self.columns(for: meetings, dayCount: days.count, prioritizing: week)

        VStack(spacing: 6) {
            dayHeader

            GeometryReader { proxy in
                let metrics = Metrics(height: proxy.size.height, gaps: gaps)
                let cardWidth = (proxy.size.width - timeColumnWidth - Self.columnSpacing * CGFloat(days.count)) / CGFloat(max(days.count, 1))
                let compactCards = cardWidth < 72

                HStack(alignment: .top, spacing: Self.columnSpacing) {
                    timeColumn(labels, metrics: metrics)

                    ForEach(days.indices, id: \.self) { index in
                        dayColumn(index, slots: slots, blocks: columns[index], metrics: metrics, compact: compactCards)
                            #if os(macOS)
                            // 各列分到的零点几像素可能不同，统一排版宽度，避免同名课程换行不一致。
                            .frame(width: max(0, floor(cardWidth)))
                            .frame(maxWidth: .infinity)
                            #endif
                    }
                }
            }
            .frame(minHeight: CGFloat(slots.count) * (Self.minimumRowHeight + 18 * (textScale - 1)) + gaps.reduce(0, +))
        }
        .background {
            if currentCourseHDR,
               #available(iOS 26.0, macOS 26.0, tvOS 26.0, visionOS 26.0, *) {
                TimetableEDRProbe(now: now, hasHeadroom: $canShowHDRGlow)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    // MARK: - 表头与时间列

    private var dayHeader: some View {
        HStack(spacing: Self.columnSpacing) {
            Color.clear
                .frame(width: timeColumnWidth, height: 1)

            ForEach(days.indices, id: \.self) { index in
                let day = days[index]

                VStack(spacing: 4) {
                    Text(day.title)
                        .font(gridFont(.caption2, size: 11, weight: day.isToday ? .bold : .medium))
                        .foregroundStyle(day.isToday ? accent : Color.secondary)

                    if let dayOfMonth = day.dayOfMonth {
                        RollingNumber(dayOfMonth, order: week)
                            .font(gridFont(.subheadline, size: 13, weight: .semibold))
                            .foregroundStyle(day.isToday ? onAccent : Color.primary)
                            .frame(width: 30 + 10 * (textScale - 1), height: 30 + 10 * (textScale - 1))
                            .background {
                                if day.isToday {
                                    Circle()
                                        .fill(accent)
                                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                                }
                            }
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(day.dayOfMonth.map { String(localized: "\(day.title) \($0)日") } ?? day.title)
                .accessibilityAddTraits(day.isToday ? .isSelected : [])
            }
        }
    }

    private func timeColumn(_ labels: [SlotLabel], metrics: Metrics) -> some View {
        ZStack(alignment: .top) {
            ForEach(labels.indices, id: \.self) { row in
                VStack(spacing: 2) {
                    Text(labels[row].start)
                        .font(gridFont(.caption2, size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.primary.opacity(0.75))

                    if let end = labels[row].end {
                        Text(end)
                            .font(gridFont(.caption2, size: 11))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: timeColumnWidth, height: metrics.rowHeight)
                .padding(.top, metrics.tops[row])
            }
        }
        .frame(width: timeColumnWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityHidden(true)
    }

    // MARK: - 每天一列

    private func dayColumn(_ index: Int, slots: [ClosedRange<Int>], blocks: [Block], metrics: Metrics, compact: Bool) -> some View {
        let day = days[index]

        // 用对齐参考线定位而不用 padding：每一块的布局范围就是卡片本身，
        // 淡出、浮现时才会以卡片中心缩放
        return ZStack(alignment: .top) {
            ForEach(metrics.tops.indices, id: \.self) { row in
                let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                let fill = shape.fill(day.isToday ? todayFill : emptyFill)
                Group {
                    if let weekday = Weekday(rawValue: index + 1),
                       !blocks.contains(where: { $0.rows.contains(row) }) {
                        fill
                            .contentShape(Rectangle())
                            .onLongPressGesture {
                                onSelectEmptySlot(weekday, slots[row])
                            }
                            .accessibilityElement()
                            .accessibilityLabel(Text("\(day.title)，第 \(slots[row].lowerBound) 至 \(slots[row].upperBound) 节"))
                            .accessibilityAddTraits(.isButton)
                            .accessibilityHint("添加课程")
                            .accessibilityInputLabels([Text("\(day.title)第\(slots[row].lowerBound)至\(slots[row].upperBound)节"),
                                                       Text("\(day.title)第\(slots[row].lowerBound)节添加课程")])
                            .accessibilityAction {
                                onSelectEmptySlot(weekday, slots[row])
                            }
                    } else {
                        fill.accessibilityHidden(true)
                    }
                }
                .frame(height: metrics.rowHeight)
                .alignmentGuide(.top) { _ in -metrics.tops[row] }
            }

            ForEach(blocks) { block in
                VStack(spacing: 2) {
                    ForEach(block.items.indices, id: \.self) { item in
                        card(block.items[item], day: day, compact: compact)
                    }
                }
                .frame(height: metrics.height(of: block.rows))
                .alignmentGuide(.top) { _ in -metrics.top(of: block.rows) }
                .transition(CourseCardTransition(reduceMotion: reduceMotion))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func card(_ item: Placement, day: Day, compact: Bool) -> some View {
        let meeting = item.meeting
        let tint = CourseTint(name: meeting.name, order: courseOrder)
        let active = meeting.weeks.contains(week)
        let location = Self.compactLocation(meeting.location)
        #if os(macOS)
        let centered = true
        #else
        let centered = compact || UIDevice.current.userInterfaceIdiom == .pad
        #endif

        return Button {
            onSelect(meeting)
        } label: {
            VStack(alignment: centered ? .center : .leading, spacing: 8) {
                Text(meeting.name)
                    .font(compact ? .system(size: compactCourseText, weight: .semibold)
                                 : gridFont(.caption, size: 12, weight: .semibold))
                    .lineLimit(compact ? 6 : 4)
                    .layoutPriority(compact ? 0 : 1)

                if let location {
                    Text(verbatim: location)
                        .contentTransition(.opacity)
                        .font(compact ? .system(size: scaledSmallText) : gridFont(.caption2, size: 11))
                        .lineLimit(compact ? 4 : 3)
                        .opacity(contrast == .increased ? 1 : 0.8)
                }
            }
            .multilineTextAlignment(centered ? .center : .leading)
            .minimumScaleFactor(compact ? 0.75 : 0.85)
            .foregroundStyle(contrast == .increased ? Color.primary : (active ? tint.text(colorScheme) : Color.primary.opacity(0.65)))
            #if os(macOS)
            .padding(.horizontal, compact ? 2.5 : 3 + 6 * (textScale - 1))
            #else
            .padding(.horizontal, compact ? 2.5 : 4 + 8 * (textScale - 1))
            #endif
            .padding(.vertical, (compact ? 6 : 5) + 6 * (textScale - 1))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: centered ? .center : .leading)
            .background { cardBackground(tint, item: item, day: day) }
            .overlay {
                if selected == meeting {
                    RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                        .strokeBorder(accent, lineWidth: 2)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        }
        .buttonStyle(CardPressStyle())
        .accessibilityLabel(accessibilityLabel(for: item, day: day))
        .accessibilityInputLabels([
            Text(verbatim: meeting.name),
            Text("\(day.title)\(meeting.name)"),
            Text("\(day.title)第\(item.sections.lowerBound)节\(meeting.name)")
        ])
        .accessibilityHint("查看课程详情")
        .contextMenu {
            if !active {
                Button("添加课程", systemImage: "plus") {
                    onSelectEmptySlot(meeting.weekday, item.sections)
                }
            }
        }
    }

    @ViewBuilder
    private func cardBackground(_ tint: CourseTint, item: Placement, day: Day) -> some View {
        let active = item.meeting.weeks.contains(week)
        let color = active ? (contrast == .increased ? Color.fiveEggsSecondarySystemGroupedBackground : tint.fill(colorScheme))
                           : Color.gray.opacity(colorScheme == .dark ? 0.28 : 0.16)
        let ongoing = active && day.isToday && campus.classTime(sections: item.sections, location: item.meeting.location)?.contains(minuteOfDay) == true
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        if #available(iOS 26.0, macOS 26.0, tvOS 26.0, visionOS 26.0, *),
           currentCourseHDR, ongoing, !differentiate, contrast != .increased {
            ZStack {
                if canShowHDRGlow {
                    RoundedRectangle(cornerRadius: Self.cornerRadius + 1, style: .continuous)
                        .strokeBorder(
                            tint.dot(colorScheme)
                                .mix(with: .white, by: 0.35)
                                .exposureAdjust(0.8)
                                .headroom(1.74),
                            lineWidth: 2
                        )
                        .padding(-2)
                        .blur(radius: 3)
                }
                shape.fill(color.exposureAdjust(0.45).headroom(1.37))
            }
            .allowedDynamicRange(.constrainedHigh)
        } else {
            shape.fill(color)
                .overlay {
                    if ongoing && (differentiate || contrast == .increased) {
                        shape.strokeBorder(Color.primary, lineWidth: 2)
                    } else if contrast == .increased {
                        shape.strokeBorder(Color.primary.opacity(0.55), lineWidth: 1)
                    }
                }
        }
    }

    private var minuteOfDay: Int {
        let clock = TimetableCampus.calendar.dateComponents([.hour, .minute], from: now)
        return (clock.hour ?? 0) * 60 + (clock.minute ?? 0)
    }

    private func accessibilityLabel(for item: Placement, day: Day) -> String {
        let meeting = item.meeting
        let interval = campus.classTime(sections: item.sections, location: meeting.location)
        let time = interval.map(TimetableCampus.timeLabel)
            ?? String(localized: "第 \(item.sections.lowerBound)–\(item.sections.upperBound) 节")

        let active = meeting.weeks.contains(week)
        let ongoing = active && day.isToday && interval?.contains(minuteOfDay) == true
        let status = active ? (ongoing ? String(localized: "正在上课") : nil) : String(localized: "所选周不上课")
        return [day.title, time, meeting.name, meeting.location, status]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: "，")
    }

    private var emptyFill: Color { Self.emptyCellFill(colorScheme) }

    private var todayFill: Color { Self.todayColumnFill(accent: accent, colorScheme) }

    /// 空格子的底色。每周缩略图也用这个，两边颜色才对得上
    static func emptyCellFill(_ scheme: ColorScheme) -> Color {
        #if os(macOS)
        scheme == .dark ? Color.white.opacity(0.04) : Color.black.opacity(0.022)
        #else
        scheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.035)
        #endif
    }

    /// 今天那一列的底色。每周缩略图也用这个
    static func todayColumnFill(accent: Color, _ scheme: ColorScheme) -> Color {
        accent.opacity(scheme == .dark ? 0.14 : 0.09)
    }

    private var onAccent: Color {
        colorScheme == .dark ? .black : .white
    }
}

/// Reads the display attached to this grid's window on each timetable tick.
private struct TimetableEDRProbe: FiveEggsPlatformView {
    let now: Date
    @Binding var hasHeadroom: Bool

    #if os(macOS)
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        Task { @MainActor in
            report(view.window?.screen?.maximumExtendedDynamicRangeColorComponentValue)
        }
    }
    #else
    func makeUIView(context: Context) -> UIView { UIView() }

    func updateUIView(_ view: UIView, context: Context) {
        #if !os(visionOS)
        Task { @MainActor in
            report(view.window?.windowScene?.screen.currentEDRHeadroom)
        }
        #endif
    }
    #endif

    private func report(_ headroom: CGFloat?) {
        let available = (headroom ?? 1) > 1
        if hasHeadroom != available { hasHeadroom = available }
    }
}

// MARK: - 数据整理

extension TimetableWeekGrid {
    fileprivate struct SlotLabel {
        var start: String
        var end: String?
    }

    /// 网格里的一节课：占哪几个时间段、实际是哪几节
    struct Placement {
        let meeting: CourseMeeting
        let rows: ClosedRange<Int>
        let sections: ClosedRange<Int>

        /// 同一门课排在同一位置，换周前后就算同一张卡片
        struct Key: Hashable {
            let weekday: Weekday
            let name: String
            let rows: ClosedRange<Int>
        }

        var key: Key { Key(weekday: meeting.weekday, name: meeting.name, rows: rows) }
    }

    /// 一个格子，或跨段合并后的一整块。时间重叠的课放进同一块，上下平分
    struct Block: Identifiable {
        var rows: ClosedRange<Int>
        var items: [Placement]
        /// 按里面的课区分：换周后同样的课留在原地，换掉的课才淡出、浮现
        var id: [Placement.Key] { items.map(\.key) }
    }

    fileprivate struct Metrics {
        let rowHeight: CGFloat
        let tops: [CGFloat]

        init(height: CGFloat, gaps: [CGFloat]) {
            let row = max(0, (height - gaps.reduce(0, +)) / CGFloat(gaps.count + 1))
            var tops: [CGFloat] = [0]
            for gap in gaps {
                tops.append(tops[tops.count - 1] + row + gap)
            }
            self.rowHeight = row
            self.tops = tops
        }

        func top(of rows: ClosedRange<Int>) -> CGFloat {
            tops[rows.lowerBound]
        }

        func height(of rows: ClosedRange<Int>) -> CGFloat {
            tops[rows.upperBound] + rowHeight - tops[rows.lowerBound]
        }
    }

    /// 周一 = 0 … 周日 = 6
    static func column(of meeting: CourseMeeting) -> Int? {
        let weekday = meeting.weekday
        if weekday == .monday { return 0 }
        if weekday == .tuesday { return 1 }
        if weekday == .wednesday { return 2 }
        if weekday == .thursday { return 3 }
        if weekday == .friday { return 4 }
        if weekday == .saturday { return 5 }
        if weekday == .sunday { return 6 }
        return nil
    }

    /// 网格里只留楼栋和教室，去掉末尾括号里的校区名；详情里仍显示完整地点
    static func compactLocation(_ location: String?) -> String? {
        guard var text = location?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        if let last = text.last, last == ")" || last == "）",
           let open = text.lastIndex(where: { $0 == "(" || $0 == "（" }), open > text.startIndex {
            text = text[..<open].trimmingCharacters(in: .whitespaces)
        }
        return text
    }

    /// 1–2、3–4 … 11–12；数据里有更晚的节次就继续往后补
    static func slots(for meetings: [CourseMeeting]) -> [ClosedRange<Int>] {
        let lastSection = max(12, meetings.flatMap(\.sections).max() ?? 0)
        return stride(from: 1, through: lastSection, by: 2).map { $0...($0 + 1) }
    }

    fileprivate static func slotIndex(of section: Int) -> Int {
        (section - 1) / 2
    }

    fileprivate func slotLabel(for sections: ClosedRange<Int>) -> SlotLabel {
        guard let text = campus.classTime(sections: sections, location: nil).map(TimetableCampus.timeLabel) else {
            return SlotLabel(start: "\(sections.lowerBound)", end: "\(sections.upperBound)")
        }
        // timeLabel 形如 “08:20–10:00”，拆成上下两行；拆不开就整行显示
        let parts = text
            .split(whereSeparator: { "–—-~～至".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return parts.count == 2 ? SlotLabel(start: parts[0], end: parts[1]) : SlotLabel(start: text, end: nil)
    }

    /// 把一周的课按天排进时间段。课表网格和每周缩略图共用
    static func columns(for meetings: [CourseMeeting], dayCount: Int, prioritizing week: Int? = nil) -> [[Block]] {
        var placements = Array(repeating: [Placement](), count: dayCount)

        // 当前周优先占用整格。跨格的非本周课程只显示没有冲突的部分，详情仍使用原始课程。
        var occupied = Array(repeating: Set<Int>(), count: dayCount)
        if let week {
            for meeting in meetings where meeting.weeks.contains(week) {
                guard let day = column(of: meeting), day < dayCount else { continue }
                for section in meeting.sections where section > 0 {
                    occupied[day].insert(slotIndex(of: section))
                }
            }
        }
        for meeting in meetings {
            guard let day = column(of: meeting), day < dayCount else { continue }
            let active = week.map { meeting.weeks.contains($0) } ?? true
            let sections = meeting.sections.filter { $0 > 0 && (active || !occupied[day].contains(slotIndex(of: $0))) }

            for rows in TimetableCampus.runs(sections.map { slotIndex(of: $0) }) {
                let inside = sections.filter { rows.contains(slotIndex(of: $0)) }
                guard let first = inside.min(), let last = inside.max() else { continue }
                placements[day].append(Placement(meeting: meeting, rows: rows, sections: first...last))
            }
        }

        return placements.map { merge($0) }
    }

    fileprivate static func merge(_ placements: [Placement]) -> [Block] {
        let sorted = placements.sorted {
            ($0.rows.lowerBound, $0.meeting.name) < ($1.rows.lowerBound, $1.meeting.name)
        }
        var blocks: [Block] = []

        for item in sorted {
            if let last = blocks.last, item.rows.lowerBound <= last.rows.upperBound {
                let index = blocks.count - 1
                blocks[index].rows = last.rows.lowerBound...max(last.rows.upperBound, item.rows.upperBound)
                // 同一门课被拆成多条记录（比如多位教师）时只画一次
                if !last.items.contains(where: {
                    $0.rows == item.rows && $0.sections == item.sections &&
                    $0.meeting.name == item.meeting.name && $0.meeting.courseID == item.meeting.courseID &&
                    $0.meeting.teachingClass == item.meeting.teachingClass && $0.meeting.location == item.meeting.location
                }) {
                    blocks[index].items.append(item)
                }
            } else {
                blocks.append(Block(rows: item.rows, items: [item]))
            }
        }
        return blocks
    }
}

// MARK: - 样式

struct CardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        CardPressBody(configuration: configuration)
    }
}

/// 按下时缩一点、淡一点。Mac 上鼠标停在卡片上时颜色深一点（深色模式下亮一点）：
/// 课程卡片和缩略图看上去不像按钮，不给点反馈看不出能点
private struct CardPressBody: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let configuration: ButtonStyleConfiguration

    #if os(macOS)
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false
    #endif

    var body: some View {
        configuration.label
            #if os(macOS)
            .brightness(isHovered ? (colorScheme == .dark ? 0.06 : -0.04) : 0)
            .scaleEffect(isHovered && !reduceMotion && !configuration.isPressed ? 1.018 : 1)
            .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: isHovered)
            .onHover { isHovered = $0 }
            #endif
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// 换周时：新出现的课带着一点模糊，从稍下方浮上来；没有了的课原地缩小、模糊、淡出。
/// 打开“减弱动态效果”时只淡入淡出
private struct CourseCardTransition: Transition {
    var reduceMotion: Bool

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .scaleEffect(scale(for: phase))
            .offset(y: phase == .willAppear && !reduceMotion ? 10 : 0)
            .blur(radius: phase.isIdentity || reduceMotion ? 0 : 5)
    }

    private func scale(for phase: TransitionPhase) -> CGFloat {
        if phase.isIdentity || reduceMotion { return 1 }
        return phase == .willAppear ? 0.86 : 0.92
    }
}
